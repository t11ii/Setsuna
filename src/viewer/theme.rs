//! Paint the frame and toolbar with GDI while keeping input, accessibility and
//! the system contrast theme in the standard Windows controls.
use super::*;
use icons::Glyph;
use std::cell::{Cell, RefCell};
use windows_sys::Win32::{
    Graphics::Dwm::{
        DWMWA_CAPTION_COLOR, DWMWA_COLOR_DEFAULT, DWMWA_TEXT_COLOR, DWMWA_USE_IMMERSIVE_DARK_MODE,
        DwmSetWindowAttribute,
    },
    UI::{
        Accessibility::{HCF_HIGHCONTRASTON, HIGHCONTRASTW},
        Controls::{
            BST_CHECKED, DRAWITEMSTRUCT, ODS_DISABLED, ODS_FOCUS, ODS_NOFOCUSRECT, ODS_SELECTED,
            WM_MOUSELEAVE,
        },
    },
};

#[derive(Clone, Copy)]
pub(super) struct Palette {
    pub(super) high_contrast: bool,
    pub(super) chrome: COLORREF,
    pub(super) canvas: COLORREF,
    pub(super) edge: COLORREF,
    pub(super) field: COLORREF,
    pub(super) hover: COLORREF,
    pub(super) selected: COLORREF,
    pub(super) text: COLORREF,
    pub(super) muted: COLORREF,
    pub(super) disabled: COLORREF,
    pub(super) accent: COLORREF,
}

const fn rgb(hex: u32) -> COLORREF {
    ((hex & 0xff) << 16) | (hex & 0xff00) | (hex >> 16)
}

const DARK: Palette = Palette {
    high_contrast: false,
    chrome: rgb(0x22252b),
    canvas: rgb(0x191b20),
    edge: rgb(0x424750),
    field: rgb(0x2b2f36),
    hover: rgb(0x343a44),
    selected: rgb(0x30443f),
    text: rgb(0xdce0e6),
    muted: rgb(0xb0b7c2),
    disabled: rgb(0x7f8793),
    accent: rgb(0x9cdbcd),
};

fn system_palette() -> Palette {
    unsafe {
        let mut contrast = HIGHCONTRASTW {
            cbSize: size_of::<HIGHCONTRASTW>() as u32,
            ..Default::default()
        };
        if SystemParametersInfoW(
            SPI_GETHIGHCONTRAST,
            contrast.cbSize,
            (&raw mut contrast).cast(),
            0,
        ) != 0
            && contrast.dwFlags & HCF_HIGHCONTRASTON == 0
        {
            return DARK;
        }
        Palette {
            high_contrast: true,
            chrome: GetSysColor(COLOR_BTNFACE),
            canvas: GetSysColor(COLOR_WINDOW),
            edge: GetSysColor(COLOR_WINDOWFRAME),
            field: GetSysColor(COLOR_WINDOW),
            hover: GetSysColor(COLOR_BTNFACE),
            selected: GetSysColor(COLOR_HIGHLIGHT),
            text: GetSysColor(COLOR_WINDOWTEXT),
            muted: GetSysColor(COLOR_WINDOWTEXT),
            disabled: GetSysColor(COLOR_GRAYTEXT),
            accent: GetSysColor(COLOR_HIGHLIGHTTEXT),
        }
    }
}

struct Brushes(HBRUSH, HBRUSH);
impl Drop for Brushes {
    fn drop(&mut self) {
        unsafe {
            DeleteObject(self.0);
            DeleteObject(self.1);
        }
    }
}

thread_local! {
    static PALETTE: Cell<Palette> = Cell::new(system_palette());
    static ICONS: RefCell<icons::Cache> = RefCell::default();
    // A control may use its returned color brush on a different DC.
    static BRUSHES: Brushes = unsafe { Brushes(CreateSolidBrush(DARK.chrome), CreateSolidBrush(DARK.field)) };
}

pub(super) fn palette() -> Palette {
    PALETTE.with(Cell::get)
}

pub(super) fn refresh(hwnd: HWND) {
    let p = system_palette();
    PALETTE.set(p);
    unsafe {
        // DWM ignores unsupported attributes on earlier Windows versions.
        for (attribute, value) in [
            (DWMWA_USE_IMMERSIVE_DARK_MODE, u32::from(!p.high_contrast)),
            (
                DWMWA_CAPTION_COLOR,
                if p.high_contrast {
                    DWMWA_COLOR_DEFAULT
                } else {
                    p.chrome
                },
            ),
            (
                DWMWA_TEXT_COLOR,
                if p.high_contrast {
                    DWMWA_COLOR_DEFAULT
                } else {
                    p.text
                },
            ),
        ] {
            DwmSetWindowAttribute(
                hwnd,
                attribute as u32,
                (&raw const value).cast(),
                size_of::<u32>() as u32,
            );
        }
        RedrawWindow(
            hwnd,
            null(),
            null_mut(),
            RDW_INVALIDATE | RDW_ERASE | RDW_ALLCHILDREN | RDW_FRAME,
        );
    }
}

pub(super) fn control_color(dc: HDC, field: bool, enabled: bool) -> LRESULT {
    let p = palette();
    let text = if !enabled {
        p.disabled
    } else if field {
        p.text
    } else {
        p.muted
    };
    unsafe {
        SetTextColor(dc, text);
        SetBkColor(dc, if field { p.field } else { p.chrome });
    }
    BRUSHES.with(|brushes| if field { brushes.1 } else { brushes.0 }) as LRESULT
}

pub(super) fn fill(dc: HDC, area: &RECT, color: COLORREF) {
    unsafe {
        SetDCBrushColor(dc, color);
        FillRect(dc, area, GetStockObject(DC_BRUSH));
    }
}

fn frame(dc: HDC, bounds: &RECT, color: COLORREF) {
    unsafe {
        SetDCBrushColor(dc, color);
        FrameRect(dc, bounds, GetStockObject(DC_BRUSH));
    }
}

pub(super) const COLOR_ROW_HEIGHT: i32 = 24;
const SWATCH_SIZE: i32 = 12;

fn ink(color: MarkColor) -> COLORREF {
    let [r, g, b] = color.rgb();
    u32::from_le_bytes([r, g, b, 0])
}

fn current_color(picker: HWND) -> MarkColor {
    let index = unsafe { SendMessageW(picker, CB_GETCURSEL, 0, 0) };
    MarkColor::ALL
        .get(index as usize)
        .copied()
        .unwrap_or_default()
}

fn swatch(hwnd: HWND, dc: HDC, area: &RECT, color: MarkColor, p: Palette) {
    let side = dips(hwnd, SWATCH_SIZE)
        .min(area.right - area.left)
        .min(area.bottom - area.top);
    if side <= 0 {
        return;
    }
    let left = (area.left + area.right - side) / 2;
    let top = (area.top + area.bottom - side) / 2;
    let bounds = RECT {
        left,
        top,
        right: left + side,
        bottom: top + side,
    };
    fill(dc, &bounds, ink(color));
    if p.high_contrast || color == MarkColor::Blue {
        frame(dc, &bounds, p.muted);
    }
}

pub(super) fn draw_color_item(item: &DRAWITEMSTRUCT) {
    let Some(&color) = MarkColor::ALL.get(item.itemID as usize) else {
        return;
    };
    let p = palette();
    let selected = item.itemState & ODS_SELECTED != 0;
    let fg = if item.itemState & ODS_DISABLED != 0 {
        p.disabled
    } else if selected {
        p.accent
    } else {
        p.text
    };
    unsafe {
        let saved = SaveDC(item.hDC);
        fill(
            item.hDC,
            &item.rcItem,
            if selected { p.selected } else { p.field },
        );
        let mut row = item.rcItem;
        let swatch_end = row.left + dips(item.hwndItem, 28);
        swatch(
            item.hwndItem,
            item.hDC,
            &RECT {
                right: swatch_end,
                ..row
            },
            color,
            p,
        );
        row.left = swatch_end;
        SetTextColor(item.hDC, fg);
        SetBkMode(item.hDC, TRANSPARENT as i32);
        DrawTextW(
            item.hDC,
            wide(color.label()).as_ptr(),
            -1,
            &mut row,
            DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX,
        );
        if item.itemState & (ODS_FOCUS | ODS_NOFOCUSRECT) == ODS_FOCUS {
            DrawFocusRect(item.hDC, &item.rcItem);
        }
        RestoreDC(item.hDC, saved);
    }
}

pub(super) fn paint_chrome(hwnd: HWND, dc: HDC) {
    let p = palette();
    let bounds = rect(hwnd);
    fill(dc, &bounds, p.chrome);
    let mut canvas_bounds = RECT::default();
    unsafe {
        let sign = GetDlgItem(hwnd, SIGN as i32);
        let mut button = RECT::default();
        if !p.high_contrast
            && !Controls::shown(GetDlgItem(hwnd, EDIT_DOCK as i32))
            && !sign.is_null()
            && GetWindowRect(sign, &mut button) != 0
        {
            MapWindowPoints(null_mut(), hwnd, (&raw mut button).cast(), 2);
            let left = button.left - dips(hwnd, toolbar::SIGN_GAP / 2);
            let inset = dips(hwnd, 5);
            fill(
                dc,
                &RECT {
                    left,
                    top: button.top + inset,
                    right: left + 1,
                    bottom: button.bottom - inset,
                },
                p.edge,
            );
        }
        let canvas = GetDlgItem(hwnd, CANVAS_ID as i32);
        if !canvas.is_null() && GetWindowRect(canvas, &mut canvas_bounds) != 0 {
            MapWindowPoints(null_mut(), hwnd, (&raw mut canvas_bounds).cast(), 2);
            for y in [canvas_bounds.top - 1, canvas_bounds.bottom] {
                fill(
                    dc,
                    &RECT {
                        top: y,
                        bottom: y + 1,
                        ..bounds
                    },
                    p.edge,
                );
            }
        }
    }
}

fn toolbar_icon(id: usize, selected: bool) -> Option<Glyph> {
    Some(match id {
        OPEN => Glyph::Open,
        PREV => Glyph::Previous,
        NEXT => Glyph::Next,
        SMALLER => Glyph::ZoomOut,
        LARGER => Glyph::ZoomIn,
        FIT => Glyph::Fit,
        FIT_WIDTH => Glyph::Width,
        find::OPEN_FIND => Glyph::Find,
        EDIT_DOCK if selected => Glyph::Done,
        EDIT_DOCK => Glyph::Edit,
        HIGHLIGHT => Glyph::Marker,
        UNDERLINE => Glyph::Underline,
        ERASER => Glyph::Eraser,
        UNDO => Glyph::Undo,
        REDO => Glyph::Redo,
        SAVE_MARKS => Glyph::Save,
        SIGN => Glyph::Sign,
        _ => return None,
    })
}

fn paint_icon(hwnd: HWND, dc: HDC, bounds: &RECT, glyph: Glyph, fg: COLORREF, bg: COLORREF) {
    let side = dips(hwnd, icons::SIZE);
    let x = if glyph == Glyph::Sign {
        dips(hwnd, 8)
    } else {
        (bounds.right - side) / 2
    };
    let y = (bounds.bottom - side) / 2;
    let info = BITMAPINFO {
        bmiHeader: BITMAPINFOHEADER {
            biSize: size_of::<BITMAPINFOHEADER>() as u32,
            biWidth: side,
            biHeight: -side,
            biPlanes: 1,
            biBitCount: 32,
            biCompression: BI_RGB,
            ..Default::default()
        },
        ..Default::default()
    };
    ICONS.with_borrow_mut(|cache| {
        let pixels = cache.pixels(glyph, side as usize, fg, bg);
        unsafe {
            SetDIBitsToDevice(
                dc,
                x,
                y,
                side as u32,
                side as u32,
                0,
                0,
                0,
                side as u32,
                pixels.as_ptr().cast(),
                &info,
                DIB_RGB_COLORS,
            );
        }
    });
    if glyph == Glyph::Marker {
        let picker = unsafe { GetDlgItem(GetParent(hwnd), COLOR as i32) };
        let underline = RECT {
            left: x + dips(hwnd, 1),
            right: x + dips(hwnd, 12),
            top: y + dips(hwnd, 14),
            bottom: y + dips(hwnd, 16),
        };
        fill(dc, &underline, ink(current_color(picker)));
    }
}

fn paint_control(hwnd: HWND, dc: HDC, hot: bool) {
    let bounds = rect(hwnd);
    let p = palette();
    unsafe {
        let saved = SaveDC(dc);
        let id = GetDlgCtrlID(hwnd) as usize;
        let combo = matches!(id, COLOR | SIGN_POSITION);
        let enabled = IsWindowEnabled(hwnd) != 0;
        let signing = id == SIGN
            && !enabled
            && Controls::shown(GetDlgItem(GetParent(hwnd), SIGN_POSITION as i32));
        let selected = signing
            || (matches!(id, HIGHLIGHT | UNDERLINE | ERASER | FIT_WIDTH | EDIT_DOCK)
                && SendMessageW(hwnd, BM_GETCHECK, 0, 0) == BST_CHECKED as isize);
        let pressed = if combo {
            SendMessageW(hwnd, CB_GETDROPPEDSTATE, 0, 0) != 0
        } else {
            SendMessageW(hwnd, BM_GETSTATE, 0, 0) as u32 & BST_PUSHED != 0
        };
        let primary = matches!(id, SIGN | SIGN_HERE) && enabled;
        let bg = if primary {
            if pressed {
                rgb(0x78bcb0)
            } else if hot {
                rgb(0xb8ebdf)
            } else {
                p.accent
            }
        } else if p.high_contrast {
            if pressed { p.selected } else { p.chrome }
        } else if enabled && pressed {
            rgb(0x414854)
        } else if selected && hot {
            rgb(0x394e48)
        } else if selected {
            p.selected
        } else if enabled && hot {
            p.hover
        } else if id == SIGN_POSITION || id == PAGE {
            p.field
        } else {
            p.chrome
        };
        let fg = if primary {
            rgb(0x162624)
        } else if !enabled && !signing {
            p.disabled
        } else if selected {
            p.accent
        } else {
            p.text
        };
        if id == SIGN && (enabled || signing) {
            fill(dc, &bounds, p.chrome);
            SelectObject(dc, GetStockObject(DC_BRUSH));
            SetDCBrushColor(dc, bg);
            SelectObject(dc, GetStockObject(DC_PEN));
            SetDCPenColor(dc, if signing { p.accent } else { bg });
            let diameter = dips(hwnd, 8);
            RoundRect(dc, 0, 0, bounds.right, bounds.bottom, diameter, diameter);
        } else {
            fill(dc, &bounds, bg);
        }
        if GetFocus() == hwnd && p.high_contrast {
            DrawFocusRect(dc, &bounds);
        } else if GetFocus() == hwnd {
            frame(dc, &bounds, if primary { p.canvas } else { p.accent });
        } else if id == SIGN_POSITION {
            frame(dc, &bounds, p.edge);
        }
        if id == COLOR {
            swatch(hwnd, dc, &bounds, current_color(hwnd), p);
            RestoreDC(dc, saved);
            return;
        }
        if let Some(glyph) = toolbar_icon(id, selected) {
            paint_icon(hwnd, dc, &bounds, glyph, fg, bg);
            if id != SIGN {
                RestoreDC(dc, saved);
                return;
            }
        }
        let font = SendMessageW(hwnd, WM_GETFONT, 0, 0) as HFONT;
        if !font.is_null() {
            SelectObject(dc, font);
        }
        SetTextColor(dc, fg);
        SetBkMode(dc, TRANSPARENT as i32);
        let mut label_bounds = bounds;
        let alignment = if id == SIGN {
            label_bounds.left = dips(hwnd, 8 + icons::SIZE + 5);
            DT_LEFT
        } else if id == SIGN_POSITION {
            label_bounds.left += dips(hwnd, 5);
            label_bounds.right -= dips(hwnd, 17);
            let x = bounds.right - dips(hwnd, 10);
            let y = bounds.bottom / 2 - dips(hwnd, 1);
            let half = dips(hwnd, 3);
            SelectObject(dc, GetStockObject(DC_PEN));
            SetDCPenColor(dc, fg);
            let chevron = [
                POINT { x: x - half, y },
                POINT { x, y: y + half },
                POINT { x: x + half, y },
            ];
            Polyline(dc, chevron.as_ptr(), chevron.len() as i32);
            DT_LEFT | DT_END_ELLIPSIS
        } else {
            DT_CENTER
        };
        // Common labels fit on the stack; ellipsize long signature field names.
        let mut text = [0u16; 256];
        let len = GetWindowTextW(hwnd, text.as_mut_ptr(), text.len() as i32);
        DrawTextW(
            dc,
            text.as_ptr(),
            len,
            &mut label_bounds,
            alignment | DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX,
        );
        RestoreDC(dc, saved);
    }
}

pub(super) fn style_control(hwnd: HWND) -> Result<(), String> {
    let procedure: SUBCLASSPROC = if matches!(
        unsafe { GetDlgCtrlID(hwnd) } as usize,
        PAGE_INPUT | find::EDIT
    ) {
        Some(edit_proc)
    } else {
        Some(control_proc)
    };
    if unsafe { SetWindowSubclass(hwnd, procedure, 1, 0) } == 0 {
        return Err("Could not apply the toolbar appearance.".into());
    }
    Ok(())
}

// The EDIT paints its own text, selection and caret. Its WS_BORDER lives
// outside the client area, so color just that border after native painting.
unsafe extern "system" fn edit_proc(
    hwnd: HWND,
    msg: u32,
    w: WPARAM,
    l: LPARAM,
    id: usize,
    _: usize,
) -> LRESULT {
    unsafe {
        if msg == WM_NCDESTROY {
            RemoveWindowSubclass(hwnd, Some(edit_proc), id);
        }
        let result = DefSubclassProc(hwnd, msg, w, l);
        if matches!(msg, WM_NCPAINT | WM_SETFOCUS | WM_KILLFOCUS) && !palette().high_contrast {
            let dc = GetWindowDC(hwnd);
            if !dc.is_null() {
                let mut bounds = RECT::default();
                GetWindowRect(hwnd, &mut bounds);
                let (x, y) = (bounds.left, bounds.top);
                OffsetRect(&mut bounds, -x, -y);
                frame(
                    dc,
                    &bounds,
                    if GetFocus() == hwnd {
                        palette().accent
                    } else {
                        palette().edge
                    },
                );
                ReleaseDC(hwnd, dc);
            }
        }
        result
    }
}

unsafe extern "system" fn control_proc(
    hwnd: HWND,
    msg: u32,
    w: WPARAM,
    l: LPARAM,
    id: usize,
    hot: usize,
) -> LRESULT {
    unsafe {
        if msg == WM_NCDESTROY {
            RemoveWindowSubclass(hwnd, Some(control_proc), id);
        } else if msg == WM_SETFONT && GetDlgCtrlID(hwnd) == COLOR as i32 {
            // Controls::fonts reapplies the font whenever the window DPI changes.
            let result = DefSubclassProc(hwnd, msg, w, l);
            // A dropdown list gives the closed field its own height and adds
            // theme-dependent padding. Match the surrounding 24-DIP buttons.
            let field = dips(hwnd, toolbar::BUTTON_SIZE) as isize;
            SendMessageW(hwnd, CB_SETDROPPEDWIDTH, dips(hwnd, 100) as usize, 0);
            SendMessageW(
                hwnd,
                CB_SETITEMHEIGHT,
                0,
                dips(hwnd, COLOR_ROW_HEIGHT) as isize,
            );
            SendMessageW(hwnd, CB_SETITEMHEIGHT, usize::MAX, field);
            let padding = rect(hwnd).bottom as isize - field;
            if padding > 0 && padding < field {
                SendMessageW(hwnd, CB_SETITEMHEIGHT, usize::MAX, field - padding);
            }
            return result;
        } else if !palette().high_contrast || GetDlgCtrlID(hwnd) == COLOR as i32 {
            // Even in a contrast theme the color field needs the full square:
            // the system arrow alone would consume almost all of its width.
            match msg {
                WM_PAINT => {
                    let mut ps = PAINTSTRUCT::default();
                    let dc = BeginPaint(hwnd, &mut ps);
                    paint_control(hwnd, dc, hot != 0);
                    EndPaint(hwnd, &ps);
                    return 0;
                }
                WM_PRINT if l as i32 & PRF_CLIENT != 0 => {
                    if l as i32 & PRF_CHECKVISIBLE == 0 || IsWindowVisible(hwnd) != 0 {
                        paint_control(hwnd, w as HDC, hot != 0);
                    }
                    return 0;
                }
                WM_PRINTCLIENT => {
                    paint_control(hwnd, w as HDC, hot != 0);
                    return 0;
                }
                WM_ERASEBKGND => return 1,
                WM_CTLCOLORLISTBOX if !palette().high_contrast => {
                    return control_color(w as HDC, true, true);
                }
                WM_MOUSEMOVE if hot == 0 => {
                    let mut track = TRACKMOUSEEVENT {
                        cbSize: size_of::<TRACKMOUSEEVENT>() as u32,
                        dwFlags: TME_LEAVE,
                        hwndTrack: hwnd,
                        dwHoverTime: 0,
                    };
                    if TrackMouseEvent(&mut track) != 0 {
                        SetWindowSubclass(hwnd, Some(control_proc), id, 1);
                        InvalidateRect(hwnd, null(), 0);
                    }
                }
                WM_MOUSELEAVE => {
                    SetWindowSubclass(hwnd, Some(control_proc), id, 0);
                    InvalidateRect(hwnd, null(), 0);
                }
                WM_SETFOCUS | WM_KILLFOCUS | WM_ENABLE | WM_UPDATEUISTATE | WM_CAPTURECHANGED
                | WM_LBUTTONDOWN | WM_LBUTTONUP | WM_LBUTTONDBLCLK | WM_KEYDOWN | WM_KEYUP
                | WM_CHAR | WM_MOUSEWHEEL | WM_COMMAND | WM_SETTEXT | BM_SETCHECK | BM_SETSTATE
                | CB_SETCURSEL | CB_SHOWDROPDOWN | CB_SELECTSTRING => {
                    let result = DefSubclassProc(hwnd, msg, w, l);
                    InvalidateRect(hwnd, null(), 0);
                    return result;
                }
                _ => {}
            }
        }
        DefSubclassProc(hwnd, msg, w, l)
    }
}
