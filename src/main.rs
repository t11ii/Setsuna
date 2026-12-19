#![cfg_attr(windows, windows_subsystem = "windows")]

#[cfg(any(windows, all(target_os = "macos", mupdf_backend), test))]
mod appearance;
#[cfg(any(windows, all(target_os = "macos", mupdf_backend), test))]
mod cli;
#[cfg(any(windows, test))]
mod continuous;
#[cfg(any(windows, all(target_os = "macos", mupdf_backend), test))]
mod highlight;
#[cfg(all(test, mupdf_backend))]
mod highlight_roundtrip;
#[cfg(any(windows, test))]
mod history;
#[cfg(all(target_os = "macos", mupdf_backend))]
mod macos_bridge;
#[cfg(all(target_os = "macos", mupdf_backend))]
mod macos_identity;
#[cfg(any(windows, all(target_os = "macos", mupdf_backend), test))]
mod pdfseal;
#[cfg(any(windows, test))]
mod preferences;
#[cfg(any(windows, test))]
mod quick_sign;
#[cfg(any(windows, all(target_os = "macos", mupdf_backend), test))]
mod raster_size;
#[cfg(any(windows, all(target_os = "macos", mupdf_backend), test))]
mod textselect;
#[cfg(windows)]
mod viewer;
#[cfg(windows)]
mod wincrypto;
#[cfg(any(windows, all(mupdf_backend, any(test, target_os = "macos"))))]
mod winpdf;

#[cfg(windows)]
fn main() {
    let args: Vec<_> = std::env::args_os().skip(1).collect();
    if cli::is_command(args.first()) {
        cli::attach_console();
        if let Err(error) = cli::run(args) {
            eprintln!("{}", serde_json::json!({"error": error}));
            std::process::exit(1);
        }
    } else {
        viewer::run(args);
    }
}

#[cfg(any(windows, all(target_os = "macos", mupdf_backend), test))]
fn write_new(path: &std::path::Path, bytes: &[u8]) -> Result<(), String> {
    stage_copy(path, bytes)?
        .persist_noclobber(path)
        .map_err(|e| format!("新しい名前で保存できません。{e}"))?;
    Ok(())
}

#[cfg(any(windows, all(target_os = "macos", mupdf_backend), test))]
fn stage_copy(path: &std::path::Path, bytes: &[u8]) -> Result<tempfile::NamedTempFile, String> {
    use std::io::Write;
    let folder = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or_else(|| std::path::Path::new("."));
    let mut file = tempfile::NamedTempFile::new_in(folder)
        .map_err(|e| format!("一時ファイルを作成できません。{e}"))?;
    file.write_all(bytes)
        .and_then(|()| file.as_file().sync_all())
        .map_err(|e| format!("ファイルを書き込めません。{e}"))?;
    Ok(file)
}

#[cfg(any(windows, all(target_os = "macos", mupdf_backend)))]
fn read_watermark(path: &std::path::Path) -> Result<Vec<u8>, String> {
    read_image_file(path, appearance::validate_watermark)
}

#[cfg(any(windows, all(target_os = "macos", mupdf_backend)))]
fn read_signature_image(path: &std::path::Path) -> Result<Vec<u8>, String> {
    read_image_file(path, appearance::validate_signature_image)
}

#[cfg(any(windows, all(target_os = "macos", mupdf_backend)))]
fn read_image_file(
    path: &std::path::Path,
    validate: impl FnOnce(&[u8]) -> Result<(), String>,
) -> Result<Vec<u8>, String> {
    use std::io::Read;
    let mut data = Vec::new();
    std::fs::File::open(path)
        .and_then(|file| {
            file.take(appearance::MAX_IMAGE_BYTES as u64 + 1)
                .read_to_end(&mut data)
        })
        .map_err(|e| format!("Could not read the image from {}.\n{e}", path.display()))?;
    validate(&data)?;
    Ok(data)
}

#[cfg(all(target_os = "macos", mupdf_backend))]
fn main() {
    use std::ffi::{CString, c_char, c_int};
    use std::os::unix::ffi::OsStrExt;
    unsafe extern "C" {
        fn sumi_mac_run(count: c_int, paths: *const *const c_char) -> c_int;
    }
    let args: Vec<_> = std::env::args_os().skip(1).collect();
    if args.len() == 1 && args[0] == "--version" {
        println!("Setsuna {}", env!("CARGO_PKG_VERSION"));
    } else if cli::is_command(args.first()) {
        if let Err(error) = cli::run(args) {
            eprintln!("{}", serde_json::json!({"error": error}));
            std::process::exit(1);
        }
    } else {
        let mut arguments = args.iter().peekable();
        let mut paths = Vec::new();
        while let Some(arg) = arguments.next() {
            if arg.as_bytes().starts_with(b"-psn_") {
                continue;
            }
            // Cocoa parses its launch-time preference override from the original argv.
            if arg == "-RestoreTabs" && arguments.peek().is_some_and(|v| *v == "YES" || *v == "NO")
            {
                arguments.next();
                continue;
            }
            paths.push(CString::new(arg.as_bytes()).expect("OS paths cannot contain NUL"));
        }
        let pointers: Vec<_> = paths.iter().map(|p| p.as_ptr()).collect();
        std::process::exit(unsafe { sumi_mac_run(pointers.len() as c_int, pointers.as_ptr()) });
    }
}

#[cfg(not(any(windows, all(target_os = "macos", mupdf_backend))))]
fn main() {
    eprintln!("Build the Windows or macOS app with SUMIPDF_MUPDF_DIR set. See README.md.");
    std::process::exit(1);
}
