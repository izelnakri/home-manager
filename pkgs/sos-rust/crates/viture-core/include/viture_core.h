// VITURE XR glasses head tracking (Rust, crates/viture-core) for Monado's drv_viture.
// SPDX-License-Identifier: MIT
#pragma once

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define VITURE_CORE_VENDOR_ID 0x35ca

typedef struct VitureCore VitureCore;

typedef struct VitureCoreSample
{
	float orientation[4];      // x, y, z, w: OpenXR axes, heading recentered
	float angular_velocity[3]; // rad/s, world space
	int64_t timestamp_ns;      // CLOCK_MONOTONIC (os_monotonic_get_ns)
} VitureCoreSample;

typedef struct VitureCoreDisplay
{
	uint32_t eye_width;  // pixels; the screen is 2 * eye_width wide (side-by-side)
	uint32_t eye_height;
	uint32_t refresh_hz;
	float half_fov_h; // radians, symmetric
	float half_fov_v;
	char name[64]; // market name, e.g. "One"
	uint32_t imu_hz;
} VitureCoreDisplay;

// 1 if vendor/product is VITURE glasses that the SDK supports (loads the SDK on first use).
int32_t
viture_core_supported(uint16_t vendor_id, uint16_t product_id);

// Opens the glasses, starts head tracking, switches to 3D side-by-side if asked. NULL on failure
// (logged). Only one device can be open at a time.
VitureCore *
viture_core_open(uint16_t product_id, bool side_by_side, VitureCoreDisplay *out_display);

// Latest sample; false until the first one arrives.
bool
viture_core_latest(const VitureCore *core, VitureCoreSample *out_sample);

// The current heading becomes "forward".
void
viture_core_recenter(const VitureCore *core);

// Stops tracking, switches the glasses back to 2D, frees core. NULL is a no-op.
void
viture_core_close(VitureCore *core);

// Where libglasses.so is loaded from ($VITURE_SDK_PATH or the build-time default).
const char *
viture_core_sdk_path(void);

#ifdef __cplusplus
}
#endif
