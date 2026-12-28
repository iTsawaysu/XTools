use std::slice;
use std::sync::atomic::{AtomicU8, Ordering};

#[repr(C)]
pub struct XtBuf {
    pub ptr: *mut u8,
    pub len: usize,
    pub cap: usize,
    pub code: i32,
}

impl XtBuf {
    pub fn ok(mut v: Vec<u8>) -> Self {
        let ptr = v.as_mut_ptr();
        let len = v.len();
        let cap = v.capacity();
        std::mem::forget(v);
        Self { ptr, len, cap, code: 0 }
    }

    pub fn ok_string(s: String) -> Self {
        Self::ok(s.into_bytes())
    }

    pub fn err(code: i32, msg: impl Into<String>) -> Self {
        let mut v = msg.into().into_bytes();
        let ptr = v.as_mut_ptr();
        let len = v.len();
        let cap = v.capacity();
        std::mem::forget(v);
        Self { ptr, len, cap, code }
    }

    pub fn cancelled() -> Self {
        Self { ptr: std::ptr::null_mut(), len: 0, cap: 0, code: -1 }
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_buf_free(buf: XtBuf) {
    if !buf.ptr.is_null() && buf.cap > 0 {
        unsafe {
            let _ = Vec::from_raw_parts(buf.ptr, buf.len, buf.cap);
        }
    }
}

#[inline(always)]
pub unsafe fn input_slice<'a>(ptr: *const u8, len: usize) -> &'a [u8] {
    if ptr.is_null() || len == 0 {
        &[]
    } else {
        unsafe { slice::from_raw_parts(ptr, len) }
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn xt_cancel_set(flag: *mut u8) {
    if !flag.is_null() {
        unsafe {
            (&*(flag as *const AtomicU8)).store(1, Ordering::Release);
        }
    }
}

#[inline(always)]
pub fn is_cancelled(flag: *const u8) -> bool {
    if flag.is_null() {
        return false;
    }
    unsafe { (&*(flag as *const AtomicU8)).load(Ordering::Acquire) != 0 }
}
