use std::ffi::{CStr, CString, c_char, c_int, c_void};
use std::os::unix::ffi::OsStrExt;
use std::path::Path;
use std::ptr::{self, NonNull};

unsafe extern "C" {
    fn sumi_native_identities(error: *mut *mut c_char) -> *mut c_char;
    fn sumi_native_choose(
        path: *const c_char,
        fingerprint: *const c_char,
        from_stdin: c_int,
        name: *mut *mut c_char,
        error: *mut *mut c_char,
    ) -> *mut c_void;
    fn sumi_native_release(identity: *mut c_void);
    fn sumi_identity_sign(
        ctx: *mut c_void,
        a: *const u8,
        na: usize,
        b: *const u8,
        nb: usize,
        der: *mut *mut u8,
        nder: *mut usize,
        error: *mut *mut c_char,
    ) -> c_int;
    fn free(ptr: *mut c_void);
}

// All strings returned by the Security.framework adapter are copied with strdup.
fn take_string(raw: *mut c_char) -> String {
    if raw.is_null() {
        return "The signing identity is unavailable.".into();
    }
    unsafe {
        let value = CStr::from_ptr(raw).to_string_lossy().into_owned();
        free(raw.cast());
        value
    }
}

pub(crate) struct SigningCertificate {
    handle: NonNull<c_void>,
    name: String,
}

impl SigningCertificate {
    pub fn list() -> Result<serde_json::Value, String> {
        let mut error = ptr::null_mut();
        let raw = unsafe { sumi_native_identities(&mut error) };
        if raw.is_null() {
            return Err(take_string(error));
        }
        serde_json::from_str(&take_string(raw)).map_err(|e| e.to_string())
    }

    pub fn choose(
        path: Option<&Path>,
        fingerprint: Option<[u8; 20]>,
        stdin: bool,
    ) -> Result<Self, String> {
        let path = path
            .map(|p| CString::new(p.as_os_str().as_bytes()))
            .transpose()
            .map_err(|e| e.to_string())?;
        let fingerprint = fingerprint.map(|bytes| {
            let hex: String = bytes.iter().map(|b| format!("{b:02x}")).collect();
            CString::new(hex).expect("hexadecimal")
        });
        let mut error = ptr::null_mut();
        let mut name = ptr::null_mut();
        let handle = unsafe {
            sumi_native_choose(
                path.as_ref().map_or(ptr::null(), |p| p.as_ptr()),
                fingerprint.as_ref().map_or(ptr::null(), |p| p.as_ptr()),
                i32::from(stdin),
                &mut name,
                &mut error,
            )
        };
        let handle = NonNull::new(handle).ok_or_else(|| take_string(error))?;
        Ok(Self {
            handle,
            name: take_string(name),
        })
    }

    pub fn display_name(&self) -> Result<String, String> {
        Ok(self.name.clone())
    }

    pub fn sign_detached(&self, a: &[u8], b: &[u8]) -> Result<Vec<u8>, String> {
        unsafe { crate::macos_bridge::detached_cms(sumi_identity_sign, self.handle.as_ptr(), a, b) }
    }
}

impl Drop for SigningCertificate {
    fn drop(&mut self) {
        unsafe {
            sumi_native_release(self.handle.as_ptr());
        }
    }
}
