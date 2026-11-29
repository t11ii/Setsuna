// SPDX-License-Identifier: AGPL-3.0-only
//! C entry points called on the owning UI thread. The handle stays valid from
//! create until its single dispose. plan's buffer is borrowed until the next
//! call on the same handle and is copied by the JNI adapter before returning.

use super::Viewport;
use std::ptr;

#[no_mangle]
extern "C" fn sv_create(
    pages: i32,
    width: i32,
    height: i32,
    density: f32,
    ratio: f64,
) -> *mut Viewport {
    Box::into_raw(Box::new(Viewport::new(
        pages, width, height, density, ratio,
    )))
}

#[no_mangle]
unsafe extern "C" fn sv_dispose(view: *mut Viewport) {
    if !view.is_null() {
        unsafe { drop(Box::from_raw(view)) }
    }
}

#[no_mangle]
unsafe extern "C" fn sv_resize(view: *mut Viewport, width: i32, height: i32) {
    if let Some(view) = unsafe { view.as_mut() } {
        view.resize(width, height);
    }
}

#[no_mangle]
unsafe extern "C" fn sv_set_ratio(view: *mut Viewport, page: i32, ratio: f64) {
    if let Some(view) = unsafe { view.as_mut() } {
        view.set_ratio(page, ratio);
    }
}

#[no_mangle]
unsafe extern "C" fn sv_scroll_by(view: *mut Viewport, dx: f64, dy: f64) {
    if let Some(view) = unsafe { view.as_mut() } {
        view.scroll_by(dx, dy);
    }
}

#[no_mangle]
unsafe extern "C" fn sv_pinch(
    view: *mut Viewport,
    old_x: f64,
    old_y: f64,
    new_x: f64,
    new_y: f64,
    factor: f64,
) {
    if let Some(view) = unsafe { view.as_mut() } {
        view.pinch(old_x, old_y, new_x, new_y, factor);
    }
}

#[no_mangle]
unsafe extern "C" fn sv_go_to(view: *mut Viewport, page: i32) {
    if let Some(view) = unsafe { view.as_mut() } {
        view.go_to(page);
    }
}

#[no_mangle]
unsafe extern "C" fn sv_page(view: *const Viewport) -> i32 {
    unsafe { view.as_ref() }.map_or(-1, Viewport::page)
}

#[no_mangle]
unsafe extern "C" fn sv_zoom(view: *const Viewport) -> f64 {
    unsafe { view.as_ref() }.map_or(1.0, Viewport::zoom)
}

#[no_mangle]
unsafe extern "C" fn sv_generation(view: *const Viewport) -> u64 {
    unsafe { view.as_ref() }.map_or(0, Viewport::generation)
}

#[no_mangle]
unsafe extern "C" fn sv_plan(view: *mut Viewport, length: *mut i32) -> *const i32 {
    let Some(length) = (unsafe { length.as_mut() }) else {
        return ptr::null();
    };
    *length = 0;
    let Some(view) = (unsafe { view.as_mut() }) else {
        return ptr::null();
    };
    let rows = view.plan();
    // Each stride has at least one pixel of gutter, so the surface limit also
    // bounds the number of rows well below jsize::MAX / 10.
    *length = (rows.len() * 10) as i32;
    rows.as_ptr().cast::<i32>()
}
