//! One open pair of glasses: SDK lifecycle (with cleanup on every failure path) and the latest
//! head orientation in OpenXR axes, recentered, with angular velocity for Monado's prediction.

use std::sync::{Arc, Mutex};

use crate::math::{angular_velocity, nwu_to_openxr, recenter, Quat, Vec3};
use crate::sdk::{error_name, Handle, Sdk, IMU_FREQUENCIES_HZ, IMU_MODE_POSE};

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Sample {
    pub orientation: Quat,
    pub angular_velocity: Vec3,
    /// CLOCK_MONOTONIC nanoseconds (Monado's clock) when the sample arrived.
    pub timestamp_ns: i64,
}

/// Receives the SDK's samples (on its USB thread) and keeps the latest one.
#[derive(Default)]
pub struct PoseSink {
    state: Mutex<SinkState>,
}

#[derive(Default)]
struct SinkState {
    reference: Option<Quat>,
    raw_last: Option<(Quat, i64)>,
    latest: Option<Sample>,
}

impl PoseSink {
    /// `data` is the SDK's [roll, pitch, yaw, qw, qx, qy, qz] (NWU).
    pub fn push(&self, data: &[f32; 7], now_ns: i64) {
        let raw = Quat { w: data[3], x: data[4], y: data[5], z: data[6] };
        let Some(q) = raw.normalized().map(nwu_to_openxr) else { return };
        let mut s = self.state.lock().unwrap_or_else(|p| p.into_inner());
        let reference = *s.reference.get_or_insert(q);
        let orientation = recenter(reference, q);
        let angular_velocity = match s.raw_last {
            Some((prev, t)) if now_ns > t => {
                angular_velocity(recenter(reference, prev), orientation, (now_ns - t) as f32 * 1e-9)
            }
            _ => Vec3::default(),
        };
        s.raw_last = Some((q, now_ns));
        s.latest = Some(Sample { orientation, angular_velocity, timestamp_ns: now_ns });
    }

    pub fn latest(&self) -> Option<Sample> {
        self.state.lock().unwrap_or_else(|p| p.into_inner()).latest
    }

    /// "Forward" becomes wherever the glasses point on the next sample.
    pub fn recenter(&self) {
        let mut s = self.state.lock().unwrap_or_else(|p| p.into_inner());
        s.reference = None;
        s.raw_last = None;
    }
}

/// The SDK's pose callback has no user pointer: it is routed to the one open tracker.
static ACTIVE: Mutex<Option<Arc<PoseSink>>> = Mutex::new(None);

extern "C" fn on_pose(data: *mut f32, _device_timestamp: u64) {
    if data.is_null() {
        return;
    }
    // SAFETY: the SDK documents 7 floats per pose sample.
    let sample: [f32; 7] = unsafe { std::ptr::read_unaligned(data.cast::<[f32; 7]>()) };
    // Never unwind into C.
    let _ = std::panic::catch_unwind(|| {
        if let Some(sink) = ACTIVE.lock().unwrap_or_else(|p| p.into_inner()).as_ref() {
            sink.push(&sample, monotonic_ns());
        }
    });
}

pub fn monotonic_ns() -> i64 {
    let mut ts = libc::timespec { tv_sec: 0, tv_nsec: 0 };
    // SAFETY: valid out-pointer; CLOCK_MONOTONIC always exists on Linux.
    unsafe { libc::clock_gettime(libc::CLOCK_MONOTONIC, &mut ts) };
    ts.tv_sec * 1_000_000_000 + ts.tv_nsec
}

#[derive(Debug, PartialEq)]
pub enum OpenError {
    AlreadyOpen,
    UnsupportedProduct(u16),
    Sdk { step: &'static str, code: i32 },
}

impl std::fmt::Display for OpenError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            OpenError::AlreadyOpen => write!(f, "another VITURE device is already open (one at a time)"),
            OpenError::UnsupportedProduct(pid) => write!(f, "product 0x{pid:04x} is not a VITURE model the SDK knows"),
            OpenError::Sdk { step, code } => write!(f, "{step} failed: {} ({code})", error_name(*code)),
        }
    }
}

pub struct Tracker<S: Sdk> {
    sdk: S,
    handle: Handle,
    sink: Arc<PoseSink>,
    /// Steps that succeeded, so Drop undoes exactly those.
    started: bool,
    imu_open: bool,
    switched_3d: bool,
    pub product_name: String,
    pub imu_hz: u32,
}

// SAFETY: the handle is only touched through `&self/&mut self` of this owner; the SDK's own
// threads synchronize internally (they call us back through `on_pose`).
unsafe impl<S: Sdk> Send for Tracker<S> {}

impl<S: Sdk> Tracker<S> {
    /// Opens the glasses and starts head tracking. `side_by_side` switches the display to 3D
    /// (3840x1080, one half per eye), which is what an XR compositor renders.
    pub fn open(sdk: S, product_id: u16, side_by_side: bool) -> Result<Self, OpenError> {
        if !sdk.is_product_id_valid(product_id) {
            return Err(OpenError::UnsupportedProduct(product_id));
        }
        let sink = Arc::new(PoseSink::default());
        {
            let mut active = ACTIVE.lock().unwrap_or_else(|p| p.into_inner());
            if active.is_some() {
                return Err(OpenError::AlreadyOpen);
            }
            *active = Some(sink.clone());
        }
        let handle = sdk.create(product_id);
        let product_name = sdk.market_name(product_id).unwrap_or_else(|| "VITURE".into());
        // From here on, Drop cleans up whatever got done.
        let mut t =
            Tracker { sdk, handle, sink, started: false, imu_open: false, switched_3d: false, product_name, imu_hz: 0 };
        if handle.is_null() {
            return Err(OpenError::Sdk { step: "create", code: -99 });
        }
        let check = |step, code: i32| if code == 0 { Ok(()) } else { Err(OpenError::Sdk { step, code }) };
        check("register_imu_pose_callback", t.sdk.register_pose_callback(handle, on_pose))?;
        check("initialize", t.sdk.initialize(handle))?;
        check("start", t.sdk.start(handle))?;
        t.started = true;
        // Fastest report rate the model supports (more samples = better prediction).
        let freq = (0..IMU_FREQUENCIES_HZ.len() as u8)
            .rev()
            .find(|&f| t.sdk.supports_imu_frequency(product_id, IMU_MODE_POSE, f))
            .unwrap_or(0);
        check("open_imu", t.sdk.open_imu(handle, IMU_MODE_POSE, freq))?;
        t.imu_open = true;
        t.imu_hz = IMU_FREQUENCIES_HZ[freq as usize];
        if side_by_side {
            check("switch_dimension(3D)", t.sdk.switch_dimension(handle, true))?;
            t.switched_3d = true;
        }
        Ok(t)
    }

    pub fn latest(&self) -> Option<Sample> {
        self.sink.latest()
    }

    pub fn recenter(&self) {
        self.sink.recenter();
    }
}

impl<S: Sdk> Drop for Tracker<S> {
    fn drop(&mut self) {
        if !self.handle.is_null() {
            if self.switched_3d {
                self.sdk.switch_dimension(self.handle, false); // leave the glasses usable as a 2D screen
            }
            if self.imu_open {
                self.sdk.close_imu(self.handle, IMU_MODE_POSE);
            }
            if self.started {
                self.sdk.stop(self.handle);
            }
            self.sdk.shutdown(self.handle);
            self.sdk.destroy(self.handle);
        }
        let mut active = ACTIVE.lock().unwrap_or_else(|p| p.into_inner());
        if active.as_ref().is_some_and(|s| Arc::ptr_eq(s, &self.sink)) {
            *active = None;
        }
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::math::Vec3;
    use crate::sdk::PoseCallback;
    use std::f32::consts::{FRAC_PI_2, FRAC_PI_6};
    use std::sync::Mutex as StdMutex;

    /// Serializes tests that use the process-wide ACTIVE slot.
    pub(crate) static SERIAL: StdMutex<()> = StdMutex::new(());

    /// In-memory SDK: records calls, can fail a chosen step, and lets the test fire the pose callback.
    #[derive(Default)]
    pub(crate) struct FakeSdk {
        pub calls: Arc<StdMutex<Vec<String>>>,
        pub fail: Option<&'static str>,
        pub callback: Arc<StdMutex<Option<PoseCallback>>>,
        pub max_freq: u8,
    }

    impl FakeSdk {
        fn rec(&self, call: String) -> i32 {
            let fails = self.fail.is_some_and(|f| call.starts_with(f));
            self.calls.lock().unwrap().push(call);
            if fails {
                -3
            } else {
                0
            }
        }
    }

    impl Sdk for FakeSdk {
        fn is_product_id_valid(&self, pid: u16) -> bool {
            pid == 0x1011
        }
        fn market_name(&self, _: u16) -> Option<String> {
            Some("One".into())
        }
        fn supports_imu_frequency(&self, _: u16, _: u8, f: u8) -> bool {
            f <= self.max_freq
        }
        fn create(&self, _: u16) -> Handle {
            let ok = self.rec("create".into()) == 0;
            Handle(if ok { std::ptr::dangling_mut() } else { std::ptr::null_mut() })
        }
        fn register_pose_callback(&self, _: Handle, cb: PoseCallback) -> i32 {
            *self.callback.lock().unwrap() = Some(cb);
            self.rec("register_imu_pose_callback".into())
        }
        fn initialize(&self, _: Handle) -> i32 {
            self.rec("initialize".into())
        }
        fn start(&self, _: Handle) -> i32 {
            self.rec("start".into())
        }
        fn open_imu(&self, _: Handle, mode: u8, f: u8) -> i32 {
            self.rec(format!("open_imu mode={mode} freq={f}"))
        }
        fn close_imu(&self, _: Handle, _: u8) -> i32 {
            self.rec("close_imu".into())
        }
        fn switch_dimension(&self, _: Handle, is_3d: bool) -> i32 {
            self.rec(format!("switch_dimension {}", is_3d as u8))
        }
        fn stop(&self, _: Handle) -> i32 {
            self.rec("stop".into())
        }
        fn shutdown(&self, _: Handle) -> i32 {
            self.rec("shutdown".into())
        }
        fn destroy(&self, _: Handle) {
            self.rec("destroy".into());
        }
    }

    fn emit(cb: PoseCallback, q_nwu: Quat) {
        let mut data = [0.0, 0.0, 0.0, q_nwu.w, q_nwu.x, q_nwu.y, q_nwu.z];
        cb(data.as_mut_ptr(), 0);
    }

    #[test]
    fn opens_in_order_and_closes_in_reverse() {
        let _g = SERIAL.lock().unwrap_or_else(|p| p.into_inner());
        let sdk = FakeSdk { max_freq: 3, ..Default::default() };
        let calls = sdk.calls.clone();
        let t = Tracker::open(sdk, 0x1011, true).unwrap();
        assert_eq!((t.product_name.as_str(), t.imu_hz), ("One", 240));
        drop(t);
        assert_eq!(
            *calls.lock().unwrap(),
            [
                "create",
                "register_imu_pose_callback",
                "initialize",
                "start",
                "open_imu mode=1 freq=3",
                "switch_dimension 1",
                "switch_dimension 0",
                "close_imu",
                "stop",
                "shutdown",
                "destroy",
            ]
        );
    }

    #[test]
    fn a_failed_step_undoes_only_what_succeeded() {
        let _g = SERIAL.lock().unwrap_or_else(|p| p.into_inner());
        let sdk = FakeSdk { fail: Some("open_imu"), ..Default::default() };
        let calls = sdk.calls.clone();
        let err = Tracker::open(sdk, 0x1011, true).err().unwrap();
        assert_eq!(err, OpenError::Sdk { step: "open_imu", code: -3 });
        assert_eq!(
            *calls.lock().unwrap(),
            [
                "create",
                "register_imu_pose_callback",
                "initialize",
                "start",
                "open_imu mode=1 freq=0",
                "stop",
                "shutdown",
                "destroy", // no close_imu / switch back: they never happened
            ]
        );
        // The slot is free again: the next open works.
        assert!(Tracker::open(FakeSdk::default(), 0x1011, false).is_ok());
    }

    #[test]
    fn unknown_products_are_refused_before_touching_usb() {
        let _g = SERIAL.lock().unwrap_or_else(|p| p.into_inner());
        let sdk = FakeSdk::default();
        let calls = sdk.calls.clone();
        assert_eq!(Tracker::open(sdk, 0x2222, false).err(), Some(OpenError::UnsupportedProduct(0x2222)));
        assert!(calls.lock().unwrap().is_empty());
    }

    #[test]
    fn only_one_device_at_a_time() {
        let _g = SERIAL.lock().unwrap_or_else(|p| p.into_inner());
        let first = Tracker::open(FakeSdk::default(), 0x1011, false).unwrap();
        assert_eq!(Tracker::open(FakeSdk::default(), 0x1011, false).err(), Some(OpenError::AlreadyOpen));
        drop(first);
        assert!(Tracker::open(FakeSdk::default(), 0x1011, false).is_ok());
    }

    #[test]
    fn poses_arrive_recentered_in_openxr_axes() {
        let _g = SERIAL.lock().unwrap_or_else(|p| p.into_inner());
        let sdk = FakeSdk::default();
        let cb_slot = sdk.callback.clone();
        let t = Tracker::open(sdk, 0x1011, false).unwrap();
        assert!(t.latest().is_none(), "no sample before the first callback");
        let cb = cb_slot.lock().unwrap().unwrap();
        let up_nwu = Vec3 { x: 0.0, y: 0.0, z: 1.0 };

        // Glasses start out facing 90° away from North: that becomes "forward".
        emit(cb, Quat::from_axis_angle(up_nwu, FRAC_PI_2));
        let s = t.latest().unwrap();
        assert!((s.orientation.w.abs() - 1.0).abs() < 1e-4, "{s:?}");

        // Turning 30° further left reads as +30° yaw (about +Y) in OpenXR.
        std::thread::sleep(std::time::Duration::from_millis(5));
        emit(cb, Quat::from_axis_angle(up_nwu, FRAC_PI_2 + FRAC_PI_6));
        let s = t.latest().unwrap();
        let fwd = s.orientation.rotate(Vec3 { x: 0.0, y: 0.0, z: -1.0 });
        assert!((fwd.x - -0.5).abs() < 1e-3 && fwd.y.abs() < 1e-3, "{fwd:?}");
        assert!(s.angular_velocity.y > 0.0, "turning left = positive yaw rate: {s:?}");

        // Recenter: the current direction becomes forward again.
        t.recenter();
        emit(cb, Quat::from_axis_angle(up_nwu, FRAC_PI_2 + FRAC_PI_6));
        assert!((t.latest().unwrap().orientation.w.abs() - 1.0).abs() < 1e-4);

        // Garbage from the device is ignored, the last good pose stays.
        let before = t.latest().unwrap();
        emit(cb, Quat { x: 0.0, y: 0.0, z: 0.0, w: 0.0 });
        assert_eq!(t.latest().unwrap(), before);
    }

    #[test]
    fn callbacks_after_close_are_harmless() {
        let _g = SERIAL.lock().unwrap_or_else(|p| p.into_inner());
        let sdk = FakeSdk::default();
        let cb_slot = sdk.callback.clone();
        drop(Tracker::open(sdk, 0x1011, false).unwrap());
        let cb = cb_slot.lock().unwrap().unwrap();
        emit(cb, Quat::IDENTITY); // SDK thread racing shutdown: must not crash
        cb(std::ptr::null_mut(), 0);
    }
}
