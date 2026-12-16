//! Actions for the just-saved copy. Keep them in the footer so the reading
//! position and the size of the rendered PDF stay unchanged.
use super::*;
use std::{os::windows::ffi::OsStrExt, path::Path};
use windows_sys::Win32::System::{
    DataExchange::{CloseClipboard, EmptyClipboard, OpenClipboard, SetClipboardData},
    Memory::{GMEM_MOVEABLE, GlobalAlloc, GlobalLock, GlobalUnlock},
    Ole::CF_HDROP,
};

pub(super) const COPY: usize = 150;
pub(super) const FOLDER: usize = 151;
pub(super) const CLOSE_ORIGINAL: usize = 152;
pub(super) const DISMISS: usize = 153;
const LABEL: usize = 154;
pub(super) const TIMER: usize = 3;
const TIMEOUT_MS: u32 = 15_000;

pub(super) struct SavedCopy {
    path: PathBuf,
    // The tab's close button is stable across tab index changes. Invalidate
    // the reference on removal, before Windows can reuse the handle.
    original: Option<HWND>,
}

#[derive(Clone, Copy)]
pub(super) struct Bar {
    label: HWND,
    copy: HWND,
    folder: HWND,
    original: HWND,
    dismiss: HWND,
}

impl Bar {
    fn new(hwnd: HWND, ui: &mut Controls) -> Result<Self, String> {
        let bar = ui.toolbar.build_row(
            ui.status,
            &[LABEL, COPY, FOLDER, CLOSE_ORIGINAL, DISMISS],
            |toolbar| {
                let button = |id, text| {
                    let control = create_child(hwnd, "BUTTON", text, id, WS_TABSTOP)?;
                    theme::style_control(control)?;
                    Ok::<_, String>(control)
                };
                Ok(Self {
                    // SS_CENTERIMAGE | SS_PATHELLIPSIS | SS_NOPREFIX
                    label: create_child(hwnd, "STATIC", "", LABEL, 0x4280)?,
                    copy: button(COPY, "Copy file")?,
                    folder: button(FOLDER, "Open folder")?,
                    original: button(CLOSE_ORIGINAL, "Close original")?,
                    dismiss: toolbar.hidden_button(DISMISS, toolbar::DISMISS_COPY)?,
                })
            },
        )?;
        bar.font(ui.font);
        Ok(bar)
    }

    pub(super) fn font(self, font: HFONT) {
        for control in [self.label, self.copy, self.folder, self.original] {
            unsafe { SendMessageW(control, WM_SETFONT, font as usize, 1) };
        }
    }

    fn show(self, ui: &Controls, visible: bool, original: bool) {
        unsafe {
            let focus = GetFocus();
            for child in [
                self.label,
                self.copy,
                self.folder,
                self.original,
                self.dismiss,
            ] {
                let shown = visible && (child != self.original || original);
                if !shown && focus == child {
                    SetFocus(ui.canvas);
                }
                ShowWindow(child, if shown { SW_SHOWNA } else { SW_HIDE });
            }
            ShowWindow(ui.status, if visible { SW_HIDE } else { SW_SHOWNA });
            Controls::layout(GetParent(ui.status));
        }
    }

    pub(super) fn layout(hwnd: HWND, place: &mut impl FnMut(HWND, i32, i32, i32, i32)) {
        let control = |id| unsafe { GetDlgItem(hwnd, id as i32) };
        let label = control(LABEL);
        if label.is_null() || !Controls::shown(label) {
            return;
        }
        let bounds = rect(hwnd);
        let s = |v| dips(hwnd, v);
        let mut right = bounds.right - s(8);
        for (id, width) in [
            (DISMISS, 24),
            (CLOSE_ORIGINAL, 100),
            (FOLDER, 92),
            (COPY, 76),
        ] {
            let button = control(id);
            if Controls::shown(button) {
                right -= s(width);
                place(button, right, bounds.bottom - s(27), s(width), s(24));
                right -= s(4);
            }
        }
        place(
            label,
            s(12),
            bounds.bottom - s(29),
            (right - s(12)).max(1),
            s(28),
        );
    }
}

impl App {
    pub(super) fn show_saved_copy(&mut self, path: PathBuf, original: Option<HWND>) {
        let bar = match self.ui.share {
            Some(bar) => bar,
            None => match Bar::new(self.hwnd, &mut self.ui) {
                Ok(bar) => {
                    self.ui.share = Some(bar);
                    bar
                }
                Err(_) => {
                    notice(
                        self.hwnd,
                        &format!("Saved the PDF.\n{}", path.display()),
                        false,
                    );
                    return;
                }
            },
        };
        let name = path.file_name().unwrap_or_default().to_string_lossy();
        set_text(bar.label, &format!("✓  {name}"));
        set_text(bar.copy, "Copy file");
        unsafe { EnableWindow(bar.original, 0) };
        self.saved_copy = Some(SavedCopy { path, original });
        bar.show(&self.ui, true, original.is_some());
        unsafe { SetTimer(self.hwnd, TIMER, TIMEOUT_MS, None) };
    }

    pub(super) fn signed_copy_ready(&self) {
        if let (Some(bar), Some(copy)) = (self.ui.share, &self.saved_copy)
            && copy.original.is_some()
            && self.path == copy.path
        {
            unsafe { EnableWindow(bar.original, 1) };
        }
    }

    pub(super) fn original_removed(&mut self, button: HWND) {
        if let (Some(bar), Some(copy)) = (self.ui.share, &mut self.saved_copy)
            && copy.original == Some(button)
        {
            copy.original = None;
            bar.show(&self.ui, true, false);
        }
    }

    pub(super) fn dismiss_copy(&mut self) {
        if self.saved_copy.take().is_some()
            && let Some(bar) = self.ui.share
        {
            unsafe { KillTimer(self.hwnd, TIMER) };
            bar.show(&self.ui, false, false);
        }
    }

    pub(super) fn copy_timeout(&mut self) {
        if let Some(bar) = self.ui.share {
            let mut point = POINT::default();
            unsafe { GetCursorPos(&mut point) };
            let hover = unsafe { WindowFromPoint(point) };
            let focus = unsafe { GetFocus() };
            if [bar.label, bar.copy, bar.folder, bar.original, bar.dismiss]
                .iter()
                .any(|&w| w == focus || w == hover)
            {
                return;
            }
        }
        self.dismiss_copy();
    }

    pub(super) fn copy_action(&mut self, id: usize) -> Result<(), String> {
        let (Some(bar), Some(copy)) = (self.ui.share, &self.saved_copy) else {
            return Ok(());
        };
        match id {
            COPY => {
                copy_file(self.hwnd, &copy.path)?;
                set_text(bar.copy, "Copied");
            }
            FOLDER => reveal_file(&copy.path)?,
            CLOSE_ORIGINAL if self.path == copy.path && !self.first_frame_pending => {
                if let Some(button) = copy.original
                    && let Some(index) = self.tabs.iter().position(|tab| tab.close_button == button)
                    && self.active_tab != Some(index)
                {
                    self.close_tab(index)?;
                }
            }
            DISMISS => self.dismiss_copy(),
            _ => {}
        }
        Ok(())
    }
}

// CF_HDROP holds a DROPFILES header followed by a double-terminated list of
// absolute UTF-16 file names. No PDF contents need to enter the UI process.
fn file_drop(path: &Path) -> Result<HGLOBAL, String> {
    let name: Vec<_> = path.as_os_str().encode_wide().chain([0, 0]).collect();
    let header = DROPFILES {
        pFiles: size_of::<DROPFILES>() as u32,
        fWide: 1,
        ..Default::default()
    };
    unsafe {
        let data = GlobalAlloc(
            GMEM_MOVEABLE,
            size_of::<DROPFILES>() + size_of_val(name.as_slice()),
        );
        if data.is_null() {
            return Err("Could not allocate clipboard data.".into());
        }
        let ptr = GlobalLock(data).cast::<DROPFILES>();
        if ptr.is_null() {
            GlobalFree(data);
            return Err("Could not prepare the file for copying.".into());
        }
        ptr.write(header);
        std::ptr::copy_nonoverlapping(name.as_ptr(), ptr.add(1).cast::<u16>(), name.len());
        GlobalUnlock(data);
        Ok(data)
    }
}

fn copy_file(hwnd: HWND, path: &Path) -> Result<(), String> {
    if !path.is_file() {
        return Err(format!(
            "The saved file is no longer available.\n{}",
            path.display()
        ));
    }
    let data = file_drop(path)?;
    unsafe {
        if OpenClipboard(hwnd) == 0 {
            GlobalFree(data);
            return Err("The clipboard is busy. Try Copy file again.".into());
        }
        let copied = EmptyClipboard() != 0 && !SetClipboardData(CF_HDROP.into(), data).is_null();
        CloseClipboard();
        // Ownership transfers to Windows only when SetClipboardData succeeds.
        if !copied {
            GlobalFree(data);
            return Err("Could not copy this file to the clipboard.".into());
        }
    }
    Ok(())
}

fn reveal_file(path: &Path) -> Result<(), String> {
    let name: Vec<_> = path.as_os_str().encode_wide().chain([0]).collect();
    let mut item = null_mut();
    unsafe {
        if SHParseDisplayName(name.as_ptr(), null_mut(), &mut item, 0, null_mut()) >= 0
            && !item.is_null()
        {
            let result = SHOpenFolderAndSelectItems(item, 0, null(), 0);
            CoTaskMemFree(item.cast());
            if result >= 0 {
                return Ok(());
            }
        }
    }
    Err(format!(
        "Could not show the saved PDF in Explorer.\n{}",
        path.display()
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shell_recognizes_a_single_unicode_pdf_without_touching_the_clipboard() {
        let path = Path::new(r"C:\契約 & Reports\署名済み 1.pdf");
        let data = file_drop(path).unwrap();
        unsafe {
            let mut buffer = [0u16; 260];
            assert_eq!(DragQueryFileW(data as HDROP, u32::MAX, null_mut(), 0), 1);
            let n = DragQueryFileW(data as HDROP, 0, buffer.as_mut_ptr(), buffer.len() as u32);
            assert_eq!(OsString::from_wide(&buffer[..n as usize]), path.as_os_str());
            GlobalFree(data);
        }
    }
}
