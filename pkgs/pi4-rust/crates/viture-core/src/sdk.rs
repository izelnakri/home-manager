//! VITURE's SDK (libglasses.so, closed source, from XRLinuxDriver's release) behind a trait.
//! `DynSdk` loads it at runtime, so Monado builds and starts without it; tests use a fake.
//!
//! Only the documented public C API is used (VITURE's viture_glasses_provider.h,
//! viture_device.h, viture_protocol_public.h): create → register pose callback → initialize →
//! start → open_imu(POSE). The pose callback carries no user pointer, so it is a plain
//! `extern "C" fn` that the tracker routes to the one open device.

use std::ffi::{c_char, c_int, c_void, CStr};
use std::path::Path;

/// The SDK's opaque XRDeviceProviderHandle. Only `create` makes one; it is passed back as is.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(transparent)]
pub struct Handle(pub *mut c_void);

impl Handle {
    pub fn is_null(self) -> bool {
        self.0.is_null()
    }
}
/// `data` = [roll, pitch, yaw, qw, qx, qy, qz] in North-West-Up; `timestamp` device time.
pub type PoseCallback = extern "C" fn(data: *mut f32, timestamp: u64);

pub const VITURE_VENDOR_ID: u16 = 0x35ca;
pub const IMU_MODE_POSE: u8 = 1;
/// VITURE_IMU_FREQUENCY_*: 60, 90, 120, 240, 500, 1000 Hz.
pub const IMU_FREQUENCIES_HZ: [u32; 6] = [60, 90, 120, 240, 500, 1000];

/// SDK error codes (viture_result.h), for readable logs.
pub fn error_name(code: c_int) -> &'static str {
    match code {
        0 => "success",
        -1 => "invalid parameter",
        -2 => "USB unavailable (no access? see udev rules)",
        -3 => "USB transfer failed",
        -4 => "not supported by this model",
        -5 => "no data",
        -6 => "data parse error",
        -7 => "device rejected",
        -8 => "calibration init failed",
        -9 => "serial number fetch failed",
        -10 => "invalid state",
        _ => "unknown error",
    }
}

pub trait Sdk: Send + Sync {
    fn is_product_id_valid(&self, product_id: u16) -> bool;
    fn market_name(&self, product_id: u16) -> Option<String>;
    fn supports_imu_frequency(&self, product_id: u16, mode: u8, frequency: u8) -> bool;

    fn create(&self, product_id: u16) -> Handle;
    fn register_pose_callback(&self, h: Handle, cb: PoseCallback) -> c_int;
    fn initialize(&self, h: Handle) -> c_int;
    fn start(&self, h: Handle) -> c_int;
    fn open_imu(&self, h: Handle, mode: u8, frequency: u8) -> c_int;
    fn close_imu(&self, h: Handle, mode: u8) -> c_int;
    /// 1 = 3D side-by-side (3840x1080, one half per eye), 0 = 2D mirrored.
    fn switch_dimension(&self, h: Handle, is_3d: bool) -> c_int;
    fn stop(&self, h: Handle) -> c_int;
    fn shutdown(&self, h: Handle) -> c_int;
    fn destroy(&self, h: Handle);
}

/// Function pointers resolved once from the shared library (kept loaded by `_lib`).
pub struct DynSdk {
    _lib: libloading::Library,
    is_product_id_valid: unsafe extern "C" fn(c_int) -> c_int,
    get_market_name: unsafe extern "C" fn(c_int, *mut c_char, *mut c_int) -> c_int,
    is_product_support_imu_frequency: unsafe extern "C" fn(c_int, c_int, c_int) -> c_int,
    create: unsafe extern "C" fn(c_int) -> Handle,
    register_imu_pose_callback: unsafe extern "C" fn(Handle, PoseCallback) -> c_int,
    initialize: unsafe extern "C" fn(Handle, *const c_char, *const c_char) -> c_int,
    start: unsafe extern "C" fn(Handle) -> c_int,
    open_imu: unsafe extern "C" fn(Handle, u8, u8) -> c_int,
    close_imu: unsafe extern "C" fn(Handle, u8) -> c_int,
    switch_dimension: unsafe extern "C" fn(Handle, c_int) -> c_int,
    stop: unsafe extern "C" fn(Handle) -> c_int,
    shutdown: unsafe extern "C" fn(Handle) -> c_int,
    destroy: unsafe extern "C" fn(Handle),
}

impl DynSdk {
    pub fn load(path: &Path) -> Result<Self, String> {
        // SAFETY: loading runs the library's initializers; this is VITURE's SDK (or the mock).
        let lib = unsafe { libloading::Library::new(path) }.map_err(|e| format!("load {}: {e}", path.display()))?;
        macro_rules! sym {
            ($name:literal) => {
                // SAFETY: the signature matches VITURE's public headers (see field types).
                *unsafe { lib.get(concat!($name, "\0").as_bytes()) }.map_err(|e| format!("{}: {e}", $name))?
            };
        }
        Ok(Self {
            is_product_id_valid: sym!("xr_device_provider_is_product_id_valid"),
            get_market_name: sym!("xr_device_provider_get_market_name"),
            is_product_support_imu_frequency: sym!("xr_device_provider_is_product_support_imu_frequency"),
            create: sym!("xr_device_provider_create"),
            register_imu_pose_callback: sym!("xr_device_provider_register_imu_pose_callback"),
            initialize: sym!("xr_device_provider_initialize"),
            start: sym!("xr_device_provider_start"),
            open_imu: sym!("xr_device_provider_open_imu"),
            close_imu: sym!("xr_device_provider_close_imu"),
            switch_dimension: sym!("xr_device_provider_switch_dimension"),
            stop: sym!("xr_device_provider_stop"),
            shutdown: sym!("xr_device_provider_shutdown"),
            destroy: sym!("xr_device_provider_destroy"),
            _lib: lib,
        })
    }
}

// SAFETY (all methods): plain C calls with the arguments the SDK documents; handles come from
// `create` and are only used by the one Tracker that owns them.
impl Sdk for DynSdk {
    fn is_product_id_valid(&self, product_id: u16) -> bool {
        unsafe { (self.is_product_id_valid)(product_id.into()) == 1 }
    }
    fn market_name(&self, product_id: u16) -> Option<String> {
        let mut buf = [0 as c_char; 64];
        let mut len = buf.len() as c_int;
        if unsafe { (self.get_market_name)(product_id.into(), buf.as_mut_ptr(), &mut len) } != 0 {
            return None;
        }
        buf[buf.len() - 1] = 0; // never trust a foreign buffer to be terminated
        let s = unsafe { CStr::from_ptr(buf.as_ptr()) }.to_string_lossy().into_owned();
        (!s.is_empty()).then_some(s)
    }
    fn supports_imu_frequency(&self, product_id: u16, mode: u8, frequency: u8) -> bool {
        unsafe { (self.is_product_support_imu_frequency)(product_id.into(), mode.into(), frequency.into()) == 1 }
    }
    fn create(&self, product_id: u16) -> Handle {
        unsafe { (self.create)(product_id.into()) }
    }
    fn register_pose_callback(&self, h: Handle, cb: PoseCallback) -> c_int {
        unsafe { (self.register_imu_pose_callback)(h, cb) }
    }
    fn initialize(&self, h: Handle) -> c_int {
        unsafe { (self.initialize)(h, std::ptr::null(), std::ptr::null()) }
    }
    fn start(&self, h: Handle) -> c_int {
        unsafe { (self.start)(h) }
    }
    fn open_imu(&self, h: Handle, mode: u8, frequency: u8) -> c_int {
        unsafe { (self.open_imu)(h, mode, frequency) }
    }
    fn close_imu(&self, h: Handle, mode: u8) -> c_int {
        unsafe { (self.close_imu)(h, mode) }
    }
    fn switch_dimension(&self, h: Handle, is_3d: bool) -> c_int {
        unsafe { (self.switch_dimension)(h, is_3d.into()) }
    }
    fn stop(&self, h: Handle) -> c_int {
        unsafe { (self.stop)(h) }
    }
    fn shutdown(&self, h: Handle) -> c_int {
        unsafe { (self.shutdown)(h) }
    }
    fn destroy(&self, h: Handle) {
        unsafe { (self.destroy)(h) }
    }
}
