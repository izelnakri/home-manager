//! A fake libglasses.so (VITURE's SDK) for testing without glasses: same exported C functions
//! as the subset viture-core uses. After open_imu it reports a head turning left at 0.5 rad/s.
//!
//!   VITURE_MOCK_LOG=/path   append every call ("open_imu 1 3", ...) to this file
//!   VITURE_MOCK_FAIL=step   make that call fail with USB_EXEC (-3), e.g. "initialize"
#![allow(clippy::missing_safety_doc)] // C API; the contract is VITURE's documented one

use std::ffi::{c_char, c_int, c_void};
use std::io::Write;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

type PoseCallback = extern "C" fn(*mut f32, u64);

const PRODUCTS: [(c_int, &str); 7] = [
    (0x1011, "One"),
    (0x1013, "One"),
    (0x1017, "One"),
    (0x1015, "Lite"),
    (0x101b, "Lite"),
    (0x1019, "Pro"),
    (0x101d, "Pro"),
];
const FREQ_HZ: [u64; 6] = [60, 90, 120, 240, 500, 1000];

struct Device {
    callback: Mutex<Option<PoseCallback>>,
    running: Arc<AtomicBool>,
    thread: Mutex<Option<JoinHandle<()>>>,
}

fn log(call: &str) -> c_int {
    if let Some(path) = std::env::var_os("VITURE_MOCK_LOG") {
        if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(path) {
            let _ = writeln!(f, "{call}");
        }
    }
    let step = call.split(' ').next().unwrap_or("");
    if std::env::var("VITURE_MOCK_FAIL").is_ok_and(|f| f == step) {
        -3
    } else {
        0
    }
}

unsafe fn device<'a>(h: *mut c_void) -> Option<&'a Device> {
    unsafe { h.cast::<Device>().as_ref() }
}

#[no_mangle]
pub extern "C" fn xr_device_provider_is_product_id_valid(product_id: c_int) -> c_int {
    PRODUCTS.iter().any(|(p, _)| *p == product_id) as c_int
}

#[no_mangle]
pub unsafe extern "C" fn xr_device_provider_get_market_name(
    product_id: c_int,
    out: *mut c_char,
    len: *mut c_int,
) -> c_int {
    let Some((_, name)) = PRODUCTS.iter().find(|(p, _)| *p == product_id) else { return -1 };
    if out.is_null() || len.is_null() || unsafe { *len } <= name.len() as c_int {
        return -1;
    }
    unsafe {
        std::ptr::copy_nonoverlapping(name.as_ptr().cast(), out, name.len());
        *out.add(name.len()) = 0;
        *len = name.len() as c_int;
    }
    0
}

#[no_mangle]
pub extern "C" fn xr_device_provider_is_product_support_imu_frequency(_pid: c_int, _mode: c_int, f: c_int) -> c_int {
    (0..=3).contains(&f) as c_int // up to 240 Hz, like a VITURE One
}

#[no_mangle]
pub extern "C" fn xr_device_provider_create(product_id: c_int) -> *mut c_void {
    if log(&format!("create {product_id:#06x}")) != 0 {
        return std::ptr::null_mut();
    }
    Box::into_raw(Box::new(Device {
        callback: Mutex::new(None),
        running: Arc::new(AtomicBool::new(false)),
        thread: Mutex::new(None),
    }))
    .cast()
}

#[no_mangle]
pub unsafe extern "C" fn xr_device_provider_register_imu_pose_callback(h: *mut c_void, cb: PoseCallback) -> c_int {
    let Some(d) = (unsafe { device(h) }) else { return -1 };
    *d.callback.lock().unwrap() = Some(cb);
    log("register_imu_pose_callback")
}

#[no_mangle]
pub extern "C" fn xr_device_provider_initialize(_h: *mut c_void, _cfg: *const c_char, _cache: *const c_char) -> c_int {
    log("initialize")
}

#[no_mangle]
pub extern "C" fn xr_device_provider_start(_h: *mut c_void) -> c_int {
    log("start")
}

#[no_mangle]
pub unsafe extern "C" fn xr_device_provider_open_imu(h: *mut c_void, mode: u8, frequency: u8) -> c_int {
    let Some(d) = (unsafe { device(h) }) else { return -1 };
    let rc = log(&format!("open_imu {mode} {frequency}"));
    if rc != 0 {
        return rc;
    }
    let Some(cb) = *d.callback.lock().unwrap() else { return -10 };
    let period = Duration::from_nanos(1_000_000_000 / FREQ_HZ[usize::from(frequency).min(5)]);
    d.running.store(true, Ordering::SeqCst);
    let running = d.running.clone();
    *d.thread.lock().unwrap() = Some(std::thread::spawn(move || {
        let t0 = Instant::now();
        while running.load(Ordering::SeqCst) {
            let yaw = 0.5 * t0.elapsed().as_secs_f32(); // turning left (about Up in NWU)
            let (s, c) = (yaw / 2.0).sin_cos();
            let mut pose = [0.0, 0.0, yaw, c, 0.0, 0.0, s]; // roll pitch yaw qw qx qy qz
            cb(pose.as_mut_ptr(), t0.elapsed().as_nanos() as u64);
            std::thread::sleep(period);
        }
    }));
    0
}

unsafe fn stop_thread(h: *mut c_void) {
    if let Some(d) = unsafe { device(h) } {
        d.running.store(false, Ordering::SeqCst);
        if let Some(t) = d.thread.lock().unwrap().take() {
            let _ = t.join();
        }
    }
}

#[no_mangle]
pub unsafe extern "C" fn xr_device_provider_close_imu(h: *mut c_void, mode: u8) -> c_int {
    unsafe { stop_thread(h) };
    log(&format!("close_imu {mode}"))
}

#[no_mangle]
pub extern "C" fn xr_device_provider_switch_dimension(_h: *mut c_void, is_3d: c_int) -> c_int {
    log(&format!("switch_dimension {is_3d}"))
}

#[no_mangle]
pub unsafe extern "C" fn xr_device_provider_stop(h: *mut c_void) -> c_int {
    unsafe { stop_thread(h) };
    log("stop")
}

#[no_mangle]
pub extern "C" fn xr_device_provider_shutdown(_h: *mut c_void) -> c_int {
    log("shutdown")
}

#[no_mangle]
pub unsafe extern "C" fn xr_device_provider_destroy(h: *mut c_void) {
    log("destroy");
    if !h.is_null() {
        unsafe { stop_thread(h) };
        drop(unsafe { Box::from_raw(h.cast::<Device>()) });
    }
}
