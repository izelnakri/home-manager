//! VITURE XR glasses head tracking for Monado.
//!
//! VITURE's SDK (closed, loaded at runtime) fuses the IMU and reports orientation; this crate
//! turns that into what an OpenXR runtime needs: OpenXR axes, recentered heading, angular
//! velocity for prediction, per-model display geometry, and a panic-free C ABI
//! (include/viture_core.h) that Monado's thin C driver (drv_viture) calls.

pub mod display;
pub mod ffi;
pub mod math;
pub mod sdk;
pub mod tracker;
