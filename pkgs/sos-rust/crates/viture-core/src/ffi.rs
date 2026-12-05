//! C ABI for Monado's drv_viture (declared in include/viture_core.h). Every entry point catches
//! panics (unwinding into C is undefined) and treats NULL pointers as "nothing to do".

use std::ffi::c_char;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::PathBuf;
use std::sync::{Arc, OnceLock};

use crate::display;
use crate::sdk::{DynSdk, Sdk, VITURE_VENDOR_ID};
use crate::tracker::Tracker;

/// Where VITURE's libglasses.so is: $VITURE_SDK_PATH, else the path baked in at build time
/// (the Nix package's XRLinuxDriver libs), else the loader's search path.
fn sdk_path() -> PathBuf {
    std::env::var_os("VITURE_SDK_PATH")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(option_env!("VITURE_SDK_DEFAULT_PATH").unwrap_or("libglasses.so")))
}

/// Loaded once per process; a failure is remembered (and logged once) rather than retried on
/// every USB probe.
fn sdk() -> Option<Arc<DynSdk>> {
    static SDK: OnceLock<Option<Arc<DynSdk>>> = OnceLock::new();
    SDK.get_or_init(|| match DynSdk::load(&sdk_path()) {
        Ok(s) => Some(Arc::new(s)),
        Err(e) => {
            eprintln!("viture: SDK unavailable, VITURE glasses are ignored: {e}");
            None
        }
    })
    .clone()
}

impl<T: Sdk + ?Sized> Sdk for Arc<T> {
    fn is_product_id_valid(&self, p: u16) -> bool {
        (**self).is_product_id_valid(p)
    }
    fn market_name(&self, p: u16) -> Option<String> {
        (**self).market_name(p)
    }
    fn supports_imu_frequency(&self, p: u16, m: u8, f: u8) -> bool {
        (**self).supports_imu_frequency(p, m, f)
    }
    fn create(&self, p: u16) -> crate::sdk::Handle {
        (**self).create(p)
    }
    fn register_pose_callback(&self, h: crate::sdk::Handle, cb: crate::sdk::PoseCallback) -> i32 {
        (**self).register_pose_callback(h, cb)
    }
    fn initialize(&self, h: crate::sdk::Handle) -> i32 {
        (**self).initialize(h)
    }
    fn start(&self, h: crate::sdk::Handle) -> i32 {
        (**self).start(h)
    }
    fn open_imu(&self, h: crate::sdk::Handle, m: u8, f: u8) -> i32 {
        (**self).open_imu(h, m, f)
    }
    fn close_imu(&self, h: crate::sdk::Handle, m: u8) -> i32 {
        (**self).close_imu(h, m)
    }
    fn switch_dimension(&self, h: crate::sdk::Handle, d: bool) -> i32 {
        (**self).switch_dimension(h, d)
    }
    fn stop(&self, h: crate::sdk::Handle) -> i32 {
        (**self).stop(h)
    }
    fn shutdown(&self, h: crate::sdk::Handle) -> i32 {
        (**self).shutdown(h)
    }
    fn destroy(&self, h: crate::sdk::Handle) {
        (**self).destroy(h)
    }
}

pub struct VitureCore(Tracker<Arc<DynSdk>>);

#[repr(C)]
pub struct VitureCoreSample {
    /// x, y, z, w (OpenXR axes, recentered).
    pub orientation: [f32; 4],
    /// rad/s, world space.
    pub angular_velocity: [f32; 3],
    /// CLOCK_MONOTONIC ns.
    pub timestamp_ns: i64,
}

#[repr(C)]
pub struct VitureCoreDisplay {
    pub eye_width: u32,
    pub eye_height: u32,
    pub refresh_hz: u32,
    pub half_fov_h: f32,
    pub half_fov_v: f32,
    /// NUL-terminated market name, e.g. "One".
    pub name: [c_char; 64],
    pub imu_hz: u32,
}

fn guard<R>(fallback: R, f: impl FnOnce() -> R) -> R {
    catch_unwind(AssertUnwindSafe(f)).unwrap_or(fallback)
}

/// 1 if this USB device is VITURE glasses the SDK supports, else 0.
#[no_mangle]
pub extern "C" fn viture_core_supported(vendor_id: u16, product_id: u16) -> i32 {
    guard(0, || (vendor_id == VITURE_VENDOR_ID && sdk().is_some_and(|s| s.is_product_id_valid(product_id))) as i32)
}

/// Opens the glasses (3D side-by-side if `side_by_side`) and fills `out_display`. NULL on failure
/// (the reason is logged to stderr, i.e. Monado's log/journal).
///
/// # Safety
/// `out_display` must be NULL or point to writable memory for one `VitureCoreDisplay`.
#[no_mangle]
pub unsafe extern "C" fn viture_core_open(
    product_id: u16,
    side_by_side: bool,
    out_display: *mut VitureCoreDisplay,
) -> *mut VitureCore {
    guard(std::ptr::null_mut(), || {
        let Some(sdk) = sdk() else { return std::ptr::null_mut() };
        match Tracker::open(sdk, product_id, side_by_side) {
            Ok(t) => {
                if let Some(out) = unsafe { out_display.as_mut() } {
                    let d = display::for_model(&t.product_name);
                    let mut name = [0 as c_char; 64];
                    for (dst, src) in name.iter_mut().zip(t.product_name.bytes().take(63)) {
                        *dst = src as c_char;
                    }
                    *out = VitureCoreDisplay {
                        eye_width: d.eye_width,
                        eye_height: d.eye_height,
                        refresh_hz: d.refresh_hz,
                        half_fov_h: d.half_fov_h,
                        half_fov_v: d.half_fov_v,
                        name,
                        imu_hz: t.imu_hz,
                    };
                }
                eprintln!("viture: {} open, head tracking at {} Hz", t.product_name, t.imu_hz);
                Box::into_raw(Box::new(VitureCore(t)))
            }
            Err(e) => {
                eprintln!("viture: open 0x{product_id:04x}: {e}");
                std::ptr::null_mut()
            }
        }
    })
}

/// Latest head orientation. false until the first sample (or for NULL arguments).
///
/// # Safety
/// `t` must be NULL or from `viture_core_open`; `out` NULL or writable.
#[no_mangle]
pub unsafe extern "C" fn viture_core_latest(t: *const VitureCore, out: *mut VitureCoreSample) -> bool {
    guard(false, || {
        let (Some(t), Some(out)) = (unsafe { t.as_ref() }, unsafe { out.as_mut() }) else { return false };
        let Some(s) = t.0.latest() else { return false };
        let q = s.orientation;
        let w = s.angular_velocity;
        *out = VitureCoreSample {
            orientation: [q.x, q.y, q.z, q.w],
            angular_velocity: [w.x, w.y, w.z],
            timestamp_ns: s.timestamp_ns,
        };
        true
    })
}

/// # Safety
/// `t` must be NULL or from `viture_core_open`.
#[no_mangle]
pub unsafe extern "C" fn viture_core_recenter(t: *const VitureCore) {
    guard((), || {
        if let Some(t) = unsafe { t.as_ref() } {
            t.0.recenter();
        }
    })
}

/// Stops tracking, puts the glasses back in 2D, frees `t`.
///
/// # Safety
/// `t` must be NULL or from `viture_core_open`, and not used afterwards.
#[no_mangle]
pub unsafe extern "C" fn viture_core_close(t: *mut VitureCore) {
    guard((), || {
        if !t.is_null() {
            drop(unsafe { Box::from_raw(t) });
        }
    })
}

/// For logs: where the SDK is looked up.
#[no_mangle]
pub extern "C" fn viture_core_sdk_path() -> *const c_char {
    static PATH: OnceLock<std::ffi::CString> = OnceLock::new();
    PATH.get_or_init(|| std::ffi::CString::new(sdk_path().to_string_lossy().into_owned()).unwrap_or_default()).as_ptr()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::CStr;

    #[test]
    fn null_arguments_are_safe() {
        unsafe {
            assert!(!viture_core_latest(std::ptr::null(), std::ptr::null_mut()));
            viture_core_recenter(std::ptr::null());
            viture_core_close(std::ptr::null_mut());
        }
    }

    #[test]
    fn non_viture_vendors_are_never_supported() {
        assert_eq!(viture_core_supported(0x3318, 0x0424), 0); // an XREAL Air
    }

    #[test]
    fn sdk_path_is_a_c_string() {
        let p = unsafe { CStr::from_ptr(viture_core_sdk_path()) };
        assert!(!p.to_bytes().is_empty());
    }
}
