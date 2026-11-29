use super::*;
use crate::highlight_roundtrip::fixture;
use lopdf::{Document, Object, dictionary};
use serde_json::{Value, json};
use std::{fs, path::Path};

fn c_path(path: &Path) -> CString {
    CString::new(path.as_os_str().as_bytes()).unwrap()
}

fn take_string(value: *mut c_char) -> String {
    assert!(!value.is_null());
    let text = unsafe { CStr::from_ptr(value) }
        .to_str()
        .unwrap()
        .to_owned();
    unsafe { sumi_mac_free_string(value) };
    text
}

fn json_result(value: *mut c_char, error: *mut c_char) -> Value {
    assert!(error.is_null(), "{}", take_string(error));
    serde_json::from_str(&take_string(value)).unwrap()
}

fn open(path: &Path) -> *mut SumiDoc {
    let mut error = ptr::null_mut();
    let handle = unsafe { sumi_mac_open(c_path(path).as_ptr(), &mut error) };
    assert!(error.is_null(), "{}", take_string(error));
    assert!(!handle.is_null());
    handle
}

#[test]
fn native_reading_uses_the_open_revision_and_returns_copyable_multiline_text() {
    let dir = tempfile::tempdir().unwrap();
    let source = dir.path().join("文書.pdf");
    fs::write(&source, fixture()).unwrap();
    let doc = open(&source);
    fs::write(&source, b"input changed after opening").unwrap();
    let mut error = ptr::null_mut();
    unsafe {
        assert_eq!(sumi_mac_pages(doc), 1);
        assert!((sumi_mac_ratio(doc, 0, &mut error) - 300.0 / 220.0).abs() < 1e-6);
        assert!(error.is_null());
        let (mut width, mut height) = (0, 0);
        let pixels = sumi_mac_render(doc, 0, 150, &mut width, &mut height, &mut error);
        assert!(!pixels.is_null());
        assert_eq!((width, height), (150, 110));
        let frame = slice::from_raw_parts(pixels, width as usize * height as usize * 4);
        assert_eq!(&frame[..4], &[255; 4]);
        assert!(
            frame
                .as_chunks::<4>()
                .0
                .iter()
                .any(|p| p[0] < 128 && p[3] == 255)
        );
        sumi_mac_free_pixels(pixels, width, height);
        let pixels = sumi_mac_render(doc, 0, u32::MAX, &mut width, &mut height, &mut error);
        assert!(!pixels.is_null());
        assert!(u64::from(width) * u64::from(height) <= crate::raster_size::FIT_PIXELS);
        sumi_mac_free_pixels(pixels, width, height);
        assert!(sumi_mac_render(doc, 1, 150, &mut width, &mut height, &mut error).is_null());
        assert_eq!((width, height), (0, 0));
        assert!(!take_string(error).is_empty());
        let selected = sumi_mac_select(doc, 0, 0.15, 0.28, 0.44, 0.42, &mut error);
        let selected = json_result(selected, error);
        assert_eq!(selected["text"], "ALPHA BRAVO\nCHARLIE DELTA");
        assert_eq!(selected["directions"], json!([0, 0]));
        let reverse = sumi_mac_select(doc, 0, 0.44, 0.42, 0.15, 0.28, &mut error);
        assert_eq!(json_result(reverse, error), selected);
        let found = sumi_mac_find(doc, 0, c"aLpHa   BRAVO".as_ptr(), &mut error);
        assert_eq!(json_result(found, error), json!([[selected["rects"][0]]]));
        let empty = sumi_mac_select(doc, 0, 0.9, 0.9, 0.15, 0.28, &mut error);
        assert_eq!(json_result(empty, error)["rects"], json!([]));
        let inspected = sumi_mac_inspect(doc, &mut error);
        assert_eq!(json_result(inspected, error)["pages"], 1);
        sumi_mac_close(doc);
    }
}

fn annotation_types(bytes: &[u8]) -> Vec<String> {
    let pdf = Document::load_mem(bytes).unwrap();
    let page = pdf.get_dictionary(pdf.page_iter().next().unwrap()).unwrap();
    crate::pdfseal::array(&pdf, page, b"Annots")
        .unwrap()
        .iter()
        .map(|reference| {
            let dict = pdf
                .get_dictionary(reference.as_reference().unwrap())
                .unwrap();
            String::from_utf8(dict.get(b"Subtype").unwrap().as_name().unwrap().to_vec()).unwrap()
        })
        .collect()
}

#[test]
fn mark_copies_preserve_colors_types_undo_and_the_original_bytes() {
    let dir = tempfile::tempdir().unwrap();
    let input = fixture();
    let source = dir.path().join("source.pdf");
    fs::write(&source, &input).unwrap();
    let doc = open(&source);
    let marked = dir.path().join("marked.pdf");
    let undone = dir.path().join("undo.pdf");
    let mut error = ptr::null_mut();
    unsafe {
        assert_eq!(sumi_mac_undo_mark(doc), 0);
        assert_eq!(
            sumi_mac_add_mark(doc, 0, 0.15, 0.28, 0.44, 0.42, 2, &mut error),
            1
        );
        assert_eq!(
            sumi_mac_add_underline(doc, 0, 0.15, 0.28, 0.44, 0.42, 3, &mut error),
            1
        );
        assert_eq!(
            sumi_mac_save_marks(doc, c_path(&marked).as_ptr(), &mut error),
            1
        );
        let saved = fs::read(&marked).unwrap();
        assert!(saved.starts_with(&input));
        assert_eq!(annotation_types(&saved), ["Highlight", "Underline"]);
        let pdf = Document::load_mem(&saved).unwrap();
        let page = pdf.get_dictionary(pdf.page_iter().next().unwrap()).unwrap();
        let annotations = crate::pdfseal::array(&pdf, page, b"Annots").unwrap();
        for (reference, color) in annotations.iter().zip([[0., 1., 0.], [0., 0., 1.]]) {
            let dict = pdf
                .get_dictionary(reference.as_reference().unwrap())
                .unwrap();
            let actual: Vec<_> = dict
                .get(b"C")
                .unwrap()
                .as_array()
                .unwrap()
                .iter()
                .map(|n| n.as_float().unwrap())
                .collect();
            assert_eq!(actual, color);
            assert_eq!(
                dict.get(b"QuadPoints").unwrap().as_array().unwrap().len(),
                16
            );
        }
        assert_eq!(
            sumi_mac_save_marks(doc, c_path(&marked).as_ptr(), &mut error),
            0
        );
        assert!(!take_string(error).is_empty());
        assert_eq!(fs::read(&marked).unwrap(), saved);
        assert_eq!(sumi_mac_undo_mark(doc), 1);
        assert_eq!(
            sumi_mac_save_marks(doc, c_path(&undone).as_ptr(), &mut error),
            1
        );
        assert_eq!(annotation_types(&fs::read(undone).unwrap()), ["Highlight"]);
        assert_eq!(sumi_mac_undo_mark(doc), 1);
        assert_eq!(sumi_mac_undo_mark(doc), 0);
        assert_eq!(fs::read(source).unwrap(), input);
        sumi_mac_close(doc);
    }
}

unsafe extern "C" {
    fn malloc(size: usize) -> *mut c_void;
}

#[derive(Default)]
struct Callback {
    calls: usize,
    first: Vec<u8>,
    second: Vec<u8>,
}

unsafe extern "C" fn capture(
    ctx: *mut c_void,
    a: *const u8,
    na: usize,
    b: *const u8,
    nb: usize,
    der: *mut *mut u8,
    nder: *mut usize,
    _err: *mut *mut c_char,
) -> c_int {
    let state = unsafe { &mut *ctx.cast::<Callback>() };
    state.calls += 1;
    state.first = unsafe { slice::from_raw_parts(a, na) }.to_vec();
    state.second = unsafe { slice::from_raw_parts(b, nb) }.to_vec();
    // Deterministic payload to check transport against /ByteRange. The native
    // identity integration tests exercise the actual Security.framework CMS.
    unsafe {
        *der = malloc(2).cast();
        if (*der).is_null() {
            return 0;
        }
        (*der).copy_from_nonoverlapping([0x30u8, 0].as_ptr(), 2);
        *nder = 2;
    }
    1
}

fn unsigned_field() -> Vec<u8> {
    let mut pdf = Document::load_mem(&fixture()).unwrap();
    let page = pdf.page_iter().next().unwrap();
    let field = pdf.add_object(dictionary! {
        "Type"=>"Annot", "Subtype"=>"Widget", "FT"=>"Sig", "T"=>Object::string_literal("Reviewer"), "P"=>page,
        "Rect"=>vec![15.into(),10.into(),140.into(),55.into()], "F"=>4,
    });
    pdf.get_dictionary_mut(page)
        .unwrap()
        .set("Annots", vec![field.into()]);
    let form = pdf.add_object(dictionary! { "Fields"=>vec![field.into()] });
    pdf.catalog_mut().unwrap().set("AcroForm", form);
    let mut bytes = Vec::new();
    pdf.save_to(&mut bytes).unwrap();
    bytes
}

#[test]
fn signing_covers_pending_marks_resolves_exact_fields_and_preserves_previous_signatures() {
    let dir = tempfile::tempdir().unwrap();
    let input = unsigned_field();
    let path = dir.path().join("input.pdf");
    let first = dir.path().join("first.pdf");
    let second = dir.path().join("second.pdf");
    fs::write(&path, &input).unwrap();
    let doc = open(&path);
    let mut error = ptr::null_mut();
    let mut state = Callback::default();
    let ctx = ptr::from_mut(&mut state).cast();
    unsafe {
        let inspected = sumi_mac_inspect(doc, &mut error);
        let inspected = json_result(inspected, error);
        assert_eq!(inspected["fields"][0]["name"], "Reviewer");
        let field = CString::new(inspected["fields"][0]["id"].as_str().unwrap()).unwrap();
        assert_eq!(
            sumi_mac_add_mark(doc, 0, 0.15, 0.28, 0.44, 0.42, 1, &mut error),
            1
        );
        let sign = |doc, field: *const c_char, out: &Path, error: &mut *mut c_char| {
            sumi_mac_sign(
                doc,
                0,
                0.5,
                0.5,
                0.9,
                0.8,
                field,
                c"Test Signer".as_ptr(),
                ptr::null(),
                ptr::null(),
                Some(capture),
                ctx,
                c_path(out).as_ptr(),
                error,
            )
        };
        assert_eq!(sign(doc, c"Reviewer".as_ptr(), &first, &mut error), 0);
        assert!(!take_string(error).is_empty());
        assert!(!first.exists());
        assert_eq!(state.calls, 0);
        fs::write(&path, b"external edit after opening").unwrap();
        assert_eq!(sign(doc, field.as_ptr(), &first, &mut error), 1);
        let signed = fs::read(&first).unwrap();
        assert!(state.first.starts_with(&input));
        assert!(signed.starts_with(&state.first));
        assert!(signed.ends_with(&state.second));
        let gap = &signed[state.first.len()..signed.len() - state.second.len()];
        assert!(gap.starts_with(b"<3000") && gap.ends_with(b">"));
        assert_eq!(annotation_types(&signed), ["Widget", "Highlight"]);
        assert_eq!(sign(doc, field.as_ptr(), &first, &mut error), 0);
        assert!(!take_string(error).is_empty());
        assert_eq!(state.calls, 1);
        assert_eq!(sumi_mac_undo_mark(doc), 1);
        sumi_mac_close(doc);
        let existing = open(&first);
        let inspected = sumi_mac_inspect(existing, &mut error);
        let inspected = json_result(inspected, error);
        assert_eq!(inspected["alreadySigned"], true);
        assert_eq!(inspected["fields"], json!([]));
        assert_eq!(
            sumi_mac_add_mark(existing, 0, 0.15, 0.28, 0.44, 0.42, 1, &mut error),
            0
        );
        assert!(!take_string(error).is_empty());
        assert_eq!(sumi_mac_undo_mark(existing), 0);
        assert_eq!(sign(existing, ptr::null(), &second, &mut error), 1);
        assert!(state.first.starts_with(&signed));
        assert!(fs::read(&second).unwrap().starts_with(&signed));
        assert_eq!(state.calls, 2);
        sumi_mac_close(existing);
    }
}
