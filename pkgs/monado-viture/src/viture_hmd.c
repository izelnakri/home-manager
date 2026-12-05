// Copyright 2026, Izel Nakri
// SPDX-License-Identifier: BSL-1.0
/*!
 * @file
 * @brief  VITURE XR glasses as a Monado HMD. Tracking, coordinate conversion, recentering and the
 *         SDK lifecycle live in viture-core (Rust, tested there); this file only describes the
 *         device to Monado and forwards poses.
 * @ingroup drv_viture
 */
#include "viture_interface.h"
#include "viture_core.h"

#include "math/m_api.h"
#include "math/m_predict.h"
#include "os/os_time.h"
#include "util/u_debug.h"
#include "util/u_device.h"
#include "util/u_distortion_mesh.h"
#include "util/u_logging.h"
#include "util/u_misc.h"
#include "util/u_var.h"

#include <stdio.h>
#include <string.h>

DEBUG_GET_ONCE_LOG_OPTION(viture_log, "VITURE_LOG", U_LOGGING_INFO)
//! VITURE_SBS=0 keeps the glasses in 2D (mirrored) mode, e.g. to debug with a normal desktop.
DEBUG_GET_ONCE_BOOL_OPTION(viture_sbs, "VITURE_SBS", true)

#define VITURE_INFO(h, ...) U_LOG_XDEV_IFL_I(&(h)->base, (h)->log_level, __VA_ARGS__)
#define VITURE_ERROR(h, ...) U_LOG_XDEV_IFL_E(&(h)->base, (h)->log_level, __VA_ARGS__)

//! Never extrapolate further than this (a stalled IMU must not spin the view).
#define VITURE_MAX_PREDICTION_S 0.1

struct viture_hmd
{
	struct xrt_device base;
	VitureCore *core;
	enum u_logging_level log_level;
	struct u_var_button recenter_btn;
	struct xrt_space_relation last; //!< for the debug UI
};

static inline struct viture_hmd *
viture_hmd(struct xrt_device *xdev)
{
	return (struct viture_hmd *)xdev;
}

static void
viture_hmd_recenter(void *ptr)
{
	viture_core_recenter(((struct viture_hmd *)ptr)->core);
}

static xrt_result_t
viture_hmd_get_tracked_pose(struct xrt_device *xdev,
                            enum xrt_input_name name,
                            int64_t at_timestamp_ns,
                            struct xrt_space_relation *out_relation)
{
	struct viture_hmd *h = viture_hmd(xdev);
	if (name != XRT_INPUT_GENERIC_HEAD_POSE) {
		U_LOG_XDEV_UNSUPPORTED_INPUT(&h->base, h->log_level, name);
		return XRT_ERROR_INPUT_UNSUPPORTED;
	}

	VitureCoreSample s;
	if (!viture_core_latest(h->core, &s)) {
		// No sample yet: identity, not tracked.
		*out_relation = (struct xrt_space_relation)XRT_SPACE_RELATION_ZERO;
		return XRT_SUCCESS;
	}

	struct xrt_space_relation rel = XRT_SPACE_RELATION_ZERO;
	rel.pose.orientation = (struct xrt_quat){s.orientation[0], s.orientation[1], s.orientation[2], s.orientation[3]};
	rel.angular_velocity = (struct xrt_vec3){s.angular_velocity[0], s.angular_velocity[1], s.angular_velocity[2]};
	rel.relation_flags = XRT_SPACE_RELATION_ORIENTATION_VALID_BIT | XRT_SPACE_RELATION_ORIENTATION_TRACKED_BIT |
	                     XRT_SPACE_RELATION_ANGULAR_VELOCITY_VALID_BIT;

	double dt = time_ns_to_s(at_timestamp_ns - s.timestamp_ns);
	if (dt < 0.0) {
		dt = 0.0;
	} else if (dt > VITURE_MAX_PREDICTION_S) {
		dt = VITURE_MAX_PREDICTION_S;
	}
	m_predict_relation(&rel, dt, out_relation);
	h->last = *out_relation;
	return XRT_SUCCESS;
}

static void
viture_hmd_destroy(struct xrt_device *xdev)
{
	struct viture_hmd *h = viture_hmd(xdev);
	u_var_remove_root(h);
	viture_core_close(h->core); // back to 2D, SDK shut down
	h->core = NULL;
	u_device_free(&h->base);
}

struct xrt_device *
viture_hmd_create(uint16_t product_id)
{
	const bool sbs = debug_get_bool_option_viture_sbs();
	VitureCoreDisplay disp;
	VitureCore *core = viture_core_open(product_id, sbs, &disp);
	if (core == NULL) {
		U_LOG_IFL_E(debug_get_log_option_viture_log(), "VITURE 0x%04x: could not open (SDK: %s)", product_id,
		            viture_core_sdk_path());
		return NULL;
	}

	enum u_device_alloc_flags flags = (enum u_device_alloc_flags)(U_DEVICE_ALLOC_HMD | U_DEVICE_ALLOC_TRACKING_NONE);
	struct viture_hmd *h = U_DEVICE_ALLOCATE(struct viture_hmd, flags, 1, 0);
	h->core = core;
	h->log_level = debug_get_log_option_viture_log();

	h->base.update_inputs = u_device_noop_update_inputs;
	h->base.get_tracked_pose = viture_hmd_get_tracked_pose;
	h->base.get_view_poses = u_device_get_view_poses;
	h->base.destroy = viture_hmd_destroy;
	h->base.name = XRT_DEVICE_GENERIC_HMD;
	h->base.device_type = XRT_DEVICE_TYPE_HMD;
	h->base.inputs[0].name = XRT_INPUT_GENERIC_HEAD_POSE;
	h->base.supported.orientation_tracking = true;
	h->base.supported.position_tracking = false;
	snprintf(h->base.str, XRT_DEVICE_NAME_LEN, "VITURE %s", disp.name);
	snprintf(h->base.serial, XRT_DEVICE_NAME_LEN, "VITURE-%04x", product_id);

	// Optical see-through: black is transparent (additive); opaque for apps that insist.
	size_t idx = 0;
	h->base.hmd->blend_modes[idx++] = XRT_BLEND_MODE_ADDITIVE;
	h->base.hmd->blend_modes[idx++] = XRT_BLEND_MODE_OPAQUE;
	h->base.hmd->blend_mode_count = idx;

	h->base.hmd->screens[0].nominal_frame_interval_ns = time_s_to_ns(1.0f / (float)disp.refresh_hz);
	// One 2*W x H screen, left half = left eye (side-by-side 3D mode).
	h->base.hmd->screens[0].w_pixels = (int)(disp.eye_width * 2);
	h->base.hmd->screens[0].h_pixels = (int)disp.eye_height;
	for (int eye = 0; eye < 2; eye++) {
		h->base.hmd->views[eye].display.w_pixels = disp.eye_width;
		h->base.hmd->views[eye].display.h_pixels = disp.eye_height;
		h->base.hmd->views[eye].viewport.x_pixels = eye * disp.eye_width;
		h->base.hmd->views[eye].viewport.y_pixels = 0;
		h->base.hmd->views[eye].viewport.w_pixels = disp.eye_width;
		h->base.hmd->views[eye].viewport.h_pixels = disp.eye_height;
		h->base.hmd->views[eye].rot = u_device_rotation_ident;
		h->base.hmd->distortion.fov[eye] = (struct xrt_fov){
		    .angle_left = -disp.half_fov_h,
		    .angle_right = disp.half_fov_h,
		    .angle_up = disp.half_fov_v,
		    .angle_down = -disp.half_fov_v,
		};
	}
	u_distortion_mesh_set_none(&h->base); // birdbath optics: no lens distortion to undo

	h->recenter_btn.cb = viture_hmd_recenter;
	h->recenter_btn.ptr = h;
	u_var_add_root(h, "VITURE", true);
	u_var_add_log_level(h, &h->log_level, "log_level");
	u_var_add_button(h, &h->recenter_btn, "Recenter");
	u_var_add_pose(h, &h->last.pose, "last_pose");

	VITURE_INFO(h, "%s: %ux%u per eye @ %u Hz, %s, IMU %u Hz", h->base.str, disp.eye_width, disp.eye_height,
	            disp.refresh_hz, sbs ? "3D side-by-side" : "2D", disp.imu_hz);
	return &h->base;
}
