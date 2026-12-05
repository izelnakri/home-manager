//! The real dlopen path (DynSdk + C ABI) against the mock SDK shared library, end to end:
//! probe → open (3D) → poses flow → close (2D) with the SDK lifecycle in the right order.
//!
//! Needs the mock built first (`cargo build -p viture-sdk-mock`); $VITURE_MOCK_SDK overrides
//! where it is (the Nix build sets it).

use std::path::PathBuf;
use std::time::{Duration, Instant};

use viture_core::ffi::*;

fn mock_path() -> PathBuf {
    std::env::var_os("VITURE_MOCK_SDK").map(PathBuf::from).unwrap_or_else(|| {
        let target = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../target");
        ["debug", "release"]
            .iter()
            .map(|p| target.join(p).join("libglasses_mock.so"))
            .find(|p| p.exists())
            .expect("build the mock first: cargo build -p viture-sdk-mock (or set VITURE_MOCK_SDK)")
    })
}

#[test]
fn glasses_session_through_the_c_abi() {
    let log = std::env::temp_dir().join(format!("viture-mock-{}.log", std::process::id()));
    // Single test in this binary: env is set before the SDK is first loaded.
    std::env::set_var("VITURE_SDK_PATH", mock_path());
    std::env::set_var("VITURE_MOCK_LOG", &log);

    assert_eq!(viture_core_supported(0x35ca, 0x1011), 1, "VITURE One");
    assert_eq!(viture_core_supported(0x35ca, 0x9999), 0, "unknown VITURE product");
    assert_eq!(viture_core_supported(0x3318, 0x1011), 0, "other vendor");

    let mut display = std::mem::MaybeUninit::<VitureCoreDisplay>::zeroed();
    let core = unsafe { viture_core_open(0x1011, true, display.as_mut_ptr()) };
    assert!(!core.is_null());
    let display = unsafe { display.assume_init() };
    let name = unsafe { std::ffi::CStr::from_ptr(display.name.as_ptr()) };
    assert_eq!((name.to_str().unwrap(), display.eye_width, display.imu_hz), ("One", 1920, 240));

    // Samples flow from the SDK thread; the mock turns the head left, i.e. positive yaw rate.
    let mut sample = std::mem::MaybeUninit::<VitureCoreSample>::zeroed();
    let deadline = Instant::now() + Duration::from_secs(5);
    let mut first = None;
    let mut turning_left = false;
    while Instant::now() < deadline && !turning_left {
        if unsafe { viture_core_latest(core, sample.as_mut_ptr()) } {
            let s = unsafe { sample.assume_init_read() };
            let t = *first.get_or_insert(s.timestamp_ns);
            turning_left = s.timestamp_ns > t && s.angular_velocity[1] > 0.4 && s.angular_velocity[1] < 0.6;
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    assert!(turning_left, "expected ~0.5 rad/s of yaw from the mock");

    unsafe { viture_core_close(core) };
    let calls = std::fs::read_to_string(&log).unwrap();
    let calls: Vec<_> = calls.lines().collect();
    assert_eq!(
        calls,
        [
            "create 0x1011",
            "register_imu_pose_callback",
            "initialize",
            "start",
            "open_imu 1 3",
            "switch_dimension 1",
            "switch_dimension 0",
            "close_imu 1",
            "stop",
            "shutdown",
            "destroy",
        ]
    );
    let _ = std::fs::remove_file(log);
}
