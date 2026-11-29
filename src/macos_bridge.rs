//! Synchronous document operations used by AppKit. Each opaque handle belongs
//! to one serialized client. The C ownership contract is in macos/document.h.
use crate::{
    appearance::Artwork,
    highlight::{self, Direction, Mark, MarkColor, MarkKind, MarkStyle, TextRun, UnitRect},
    pdfseal::{self, Target},
    textselect::{SearchPageCache, SelectablePage, TextDocument},
};
use serde::Serialize;
use std::{
    ffi::{CStr, CString, OsStr, c_char, c_int, c_void},
    io::ErrorKind,
    os::unix::ffi::OsStrExt,
    path::PathBuf,
    ptr, slice,
};

pub(crate) struct SumiDoc {
    text: TextDocument,
    search: SearchPageCache,
    selection_page: Option<(u32, SelectablePage)>,
    editable: Option<Result<(), String>>,
    marks: Vec<Mark>,
}

impl SumiDoc {
    fn bytes(&self) -> Result<Vec<u8>, String> {
        self.text.document.signing_source().read_bytes()
    }

    fn annotated_bytes(&self) -> Result<Vec<u8>, String> {
        highlight::annotate(self.bytes()?, &self.marks)
    }

    fn selection(&mut self, page: u32, points: [f64; 4]) -> Result<(String, Vec<TextRun>), String> {
        let [x0, y0, x1, y1] = unit_points(points)?;
        if self.selection_page.as_ref().map(|p| p.0) != Some(page) {
            self.selection_page = Some((page, self.text.selectable_page(page)?));
        }
        let (_, layout) = self.selection_page.as_ref().unwrap();
        Ok(layout.selection(x0, y0, x1, y1))
    }

    fn add_mark(
        &mut self,
        page: u32,
        points: [f64; 4],
        color: c_int,
        kind: MarkKind,
    ) -> Result<(), String> {
        let color = *MarkColor::ALL
            .get(color as usize)
            .ok_or("不明な注釈の色です。")?;
        if self.editable.is_none() {
            let bytes = self.bytes()?;
            self.editable = Some(pdfseal::editable_document(&bytes).map(|_| ()));
        }
        self.editable.as_ref().unwrap().clone()?;
        let (_, runs) = self.selection(page, points)?;
        if runs.is_empty() {
            return Err("注釈を付ける文字の上からドラッグしてください。".into());
        }
        self.marks.push(Mark {
            page,
            style: MarkStyle { kind, color },
            runs,
        });
        Ok(())
    }
}

fn unit_points(points: [f64; 4]) -> Result<[f32; 4], String> {
    if points.iter().all(|value| (0.0..=1.0).contains(value)) {
        Ok(points.map(|value| value as f32))
    } else {
        Err("ページ上の座標を 0 から 1 の範囲で指定してください。".into())
    }
}

fn unit_rect(rect: UnitRect) -> [f32; 4] {
    [rect.left, rect.top, rect.right, rect.bottom]
}

// The following private helpers are only called by the C entry points with
// borrowed pointers valid for that call. Copy strings before invoking callbacks.
fn with_doc<T>(
    handle: *mut SumiDoc,
    operation: impl FnOnce(&mut SumiDoc) -> Result<T, String>,
) -> Result<T, String> {
    let doc = unsafe { handle.as_mut() }.ok_or("PDF が開かれていません。")?;
    operation(doc)
}

fn path_arg(value: *const c_char) -> Result<PathBuf, String> {
    if value.is_null() {
        return Err("ファイル名を指定してください。".into());
    }
    let bytes = unsafe { CStr::from_ptr(value) }.to_bytes();
    if bytes.is_empty() {
        return Err("ファイル名を指定してください。".into());
    }
    Ok(PathBuf::from(OsStr::from_bytes(bytes)))
}

fn new_destination(value: *const c_char) -> Result<PathBuf, String> {
    let path = path_arg(value)?;
    match path.symlink_metadata() {
        Ok(_) => Err("出力先が既に存在します。新しい名前を指定してください。".into()),
        Err(e) if e.kind() == ErrorKind::NotFound => Ok(path),
        Err(e) => Err(format!("出力先を確認できません。\n{e}")),
    }
}

fn text_arg(value: *const c_char) -> Result<String, String> {
    if value.is_null() {
        return Err("文字列が指定されていません。".into());
    }
    unsafe { CStr::from_ptr(value) }
        .to_str()
        .map(str::to_owned)
        .map_err(|e| e.to_string())
}

fn result<T>(
    error: *mut *mut c_char,
    failure: T,
    operation: impl FnOnce() -> Result<T, String>,
) -> T {
    if !error.is_null() {
        unsafe { *error = ptr::null_mut() };
    }
    match operation() {
        Ok(value) => value,
        Err(message) => {
            if !error.is_null() {
                let message = CString::new(message.replace('\0', "�")).unwrap();
                unsafe { *error = message.into_raw() };
            }
            failure
        }
    }
}

fn json_string(value: &impl Serialize) -> Result<*mut c_char, String> {
    let bytes = serde_json::to_vec(value).map_err(|e| e.to_string())?;
    Ok(CString::new(bytes).map_err(|e| e.to_string())?.into_raw())
}

#[unsafe(no_mangle)]
pub(crate) unsafe extern "C" fn sumi_mac_open(
    path: *const c_char,
    err: *mut *mut c_char,
) -> *mut SumiDoc {
    result(err, ptr::null_mut(), || {
        let text = TextDocument::open_file(&path_arg(path)?)?;
        Ok(Box::into_raw(Box::new(SumiDoc {
            text,
            search: SearchPageCache::default(),
            selection_page: None,
            editable: None,
            marks: Vec::new(),
        })))
    })
}

#[unsafe(no_mangle)]
pub(crate) unsafe extern "C" fn sumi_mac_close(doc: *mut SumiDoc) {
    if !doc.is_null() {
        drop(unsafe { Box::from_raw(doc) });
    }
}

#[unsafe(no_mangle)]
pub(crate) unsafe extern "C" fn sumi_mac_pages(doc: *mut SumiDoc) -> u32 {
    unsafe { doc.as_ref() }.map_or(0, |d| d.text.document.page_count())
}

#[unsafe(no_mangle)]
pub(crate) unsafe extern "C" fn sumi_mac_ratio(
    doc: *mut SumiDoc,
    page: u32,
    err: *mut *mut c_char,
) -> f64 {
    result(err, 0.0, || {
        with_doc(doc, |d| d.text.document.page_ratio(page))
    })
}

#[unsafe(no_mangle)]
pub(crate) unsafe extern "C" fn sumi_mac_render(
    doc: *mut SumiDoc,
    page: u32,
    requested_width: u32,
    width: *mut u32,
    height: *mut u32,
    err: *mut *mut c_char,
) -> *mut u8 {
    result(err, ptr::null_mut(), || {
        if width.is_null() || height.is_null() || width == height {
            return Err("描画サイズの出力先が不正です。".into());
        }
        unsafe {
            *width = 0;
            *height = 0;
        }
        let bitmap = with_doc(doc, |d| d.text.document.render_width(page, requested_width))?;
        unsafe {
            *width = bitmap.width;
            *height = bitmap.height;
        }
        Ok(Box::into_raw(bitmap.pixels.into_boxed_slice()).cast::<u8>())
    })
}

#[unsafe(no_mangle)]
pub(crate) unsafe extern "C" fn sumi_mac_free_pixels(pixels: *mut u8, width: u32, height: u32) {
    if !pixels.is_null() {
        // The caller supplies the dimensions returned with this allocation.
        let len = width as usize * height as usize * 4;
        drop(unsafe { Box::from_raw(ptr::slice_from_raw_parts_mut(pixels, len)) });
    }
}

#[derive(Serialize)]
struct Selection {
    text: String,
    rects: Vec<[f32; 4]>,
    directions: Vec<u8>,
}

#[unsafe(no_mangle)]
pub(crate) unsafe extern "C" fn sumi_mac_select(
    doc: *mut SumiDoc,
    page: u32,
    x0: f64,
    y0: f64,
    x1: f64,
    y1: f64,
    err: *mut *mut c_char,
) -> *mut c_char {
    result(err, ptr::null_mut(), || {
        let (text, runs) = with_doc(doc, |d| d.selection(page, [x0, y0, x1, y1]))?;
        let rects = runs.iter().map(|r| unit_rect(r.bounds)).collect();
        let directions = runs
            .iter()
            .map(|r| match r.direction {
                Direction::Right => 0,
                Direction::Down => 1,
                Direction::Left => 2,
                Direction::Up => 3,
            })
            .collect();
        json_string(&Selection {
            text,
            rects,
            directions,
        })
    })
}

#[unsafe(no_mangle)]
pub(crate) unsafe extern "C" fn sumi_mac_find(
    doc: *mut SumiDoc,
    page: u32,
    query: *const c_char,
    err: *mut *mut c_char,
) -> *mut c_char {
    result(err, ptr::null_mut(), || {
        let query = text_arg(query)?;
        let hits = with_doc(doc, |d| d.search.search(&d.text, page, &query))?;
        let rects: Vec<Vec<_>> = hits
            .into_iter()
            .map(|hit| hit.into_iter().map(unit_rect).collect())
            .collect();
        json_string(&rects)
    })
}

#[unsafe(no_mangle)]
pub(crate) unsafe extern "C" fn sumi_mac_add_mark(
    doc: *mut SumiDoc,
    page: u32,
    x0: f64,
    y0: f64,
    x1: f64,
    y1: f64,
    color: c_int,
    err: *mut *mut c_char,
) -> c_int {
    result(err, 0, || {
        with_doc(doc, |d| {
            d.add_mark(page, [x0, y0, x1, y1], color, MarkKind::Highlight)
        })
        .map(|_| 1)
    })
}

#[unsafe(no_mangle)]
pub(crate) unsafe extern "C" fn sumi_mac_add_underline(
    doc: *mut SumiDoc,
    page: u32,
    x0: f64,
    y0: f64,
    x1: f64,
    y1: f64,
    color: c_int,
    err: *mut *mut c_char,
) -> c_int {
    result(err, 0, || {
        with_doc(doc, |d| {
            d.add_mark(page, [x0, y0, x1, y1], color, MarkKind::Underline)
        })
        .map(|_| 1)
    })
}

#[unsafe(no_mangle)]
pub(crate) unsafe extern "C" fn sumi_mac_undo_mark(doc: *mut SumiDoc) -> c_int {
    unsafe { doc.as_mut() }
        .is_some_and(|d| d.marks.pop().is_some())
        .into()
}

#[unsafe(no_mangle)]
pub(crate) unsafe extern "C" fn sumi_mac_save_marks(
    doc: *mut SumiDoc,
    out: *const c_char,
    err: *mut *mut c_char,
) -> c_int {
    result(err, 0, || {
        let output = new_destination(out)?;
        let bytes = with_doc(doc, |d| d.annotated_bytes())?;
        crate::write_new(&output, &bytes)?;
        Ok(1)
    })
}

#[unsafe(no_mangle)]
pub(crate) unsafe extern "C" fn sumi_mac_inspect(
    doc: *mut SumiDoc,
    err: *mut *mut c_char,
) -> *mut c_char {
    result(err, ptr::null_mut(), || {
        let bytes = with_doc(doc, |d| d.bytes())?;
        json_string(&pdfseal::inspect(&bytes)?)
    })
}

pub(crate) type SumiSigner = unsafe extern "C" fn(
    *mut c_void,
    *const u8,
    usize,
    *const u8,
    usize,
    *mut *mut u8,
    *mut usize,
    *mut *mut c_char,
) -> c_int;

unsafe extern "C" {
    fn free(allocation: *mut c_void);
}

/// The callback borrows both byte ranges and returns malloc-owned buffers.
/// Its context must remain valid for the synchronous call.
pub(crate) unsafe fn detached_cms(
    callback: SumiSigner,
    context: *mut c_void,
    a: &[u8],
    b: &[u8],
) -> Result<Vec<u8>, String> {
    let mut der = ptr::null_mut();
    let mut len = 0;
    let mut error = ptr::null_mut();
    let ok = unsafe {
        callback(
            context,
            a.as_ptr(),
            a.len(),
            b.as_ptr(),
            b.len(),
            &mut der,
            &mut len,
            &mut error,
        )
    };
    let output = if ok == 0 {
        let message = if error.is_null() {
            "証明書で署名できませんでした。".into()
        } else {
            unsafe { CStr::from_ptr(error) }
                .to_string_lossy()
                .into_owned()
        };
        Err(message)
    } else if der.is_null() || !(1..=pdfseal::CMS_CAPACITY).contains(&len) {
        Err(format!(
            "署名データが空、または上限（{} バイト）を超えています。",
            pdfseal::CMS_CAPACITY
        ))
    } else {
        Ok(unsafe { slice::from_raw_parts(der, len) }.to_vec())
    };
    unsafe {
        free(der.cast());
        free(error.cast());
    }
    output
}

#[unsafe(no_mangle)]
pub(crate) unsafe extern "C" fn sumi_mac_sign(
    doc: *mut SumiDoc,
    page: u32,
    left: f64,
    top: f64,
    right: f64,
    bottom: f64,
    field: *const c_char,
    name: *const c_char,
    watermark_path: *const c_char,
    signature_image_path: *const c_char,
    signer: Option<SumiSigner>,
    ctx: *mut c_void,
    out: *const c_char,
    err: *mut *mut c_char,
) -> c_int {
    result(err, 0, || {
        let output = new_destination(out)?;
        let signer = signer.ok_or("署名用の証明書が指定されていません。")?;
        let name = text_arg(name)?;
        let target = if field.is_null() {
            let rect = unit_points([left, top, right, bottom])?;
            Target::Area {
                page: page.checked_add(1).ok_or("ページ番号が範囲外です。")?,
                rect,
            }
        } else {
            Target::Field(text_arg(field)?)
        };
        let watermark = (!watermark_path.is_null())
            .then(|| crate::read_watermark(&path_arg(watermark_path)?))
            .transpose()?;
        let signature_image = (!signature_image_path.is_null())
            .then(|| crate::read_signature_image(&path_arg(signature_image_path)?))
            .transpose()?;
        let artwork = Artwork {
            watermark: watermark.as_deref(),
            signature_image: signature_image.as_deref(),
        };
        let bytes = with_doc(doc, |d| d.annotated_bytes())?;
        let signed = pdfseal::sign_visible(bytes, &target, &name, artwork, |a, b| unsafe {
            detached_cms(signer, ctx, a, b)
        })?;
        crate::write_new(&output, &signed)?;
        Ok(1)
    })
}

#[unsafe(no_mangle)]
pub(crate) unsafe extern "C" fn sumi_mac_free_string(value: *mut c_char) {
    if !value.is_null() {
        drop(unsafe { CString::from_raw(value) });
    }
}

#[cfg(test)]
#[path = "macos_bridge_tests.rs"]
mod tests;
