// Copyright 2026, Izel Nakri
// SPDX-License-Identifier: BSL-1.0
/*!
 * @file
 * @brief  Builder for VITURE XR glasses: any USB device with VITURE's vendor id whose product the
 *         SDK supports (so new models work without a PID table here).
 * @ingroup drv_viture
 */
#include "xrt/xrt_prober.h"
#include "util/u_builders.h"
#include "util/u_misc.h"
#include "util/u_logging.h"
#include "util/u_system_helpers.h"

#include "viture/viture_interface.h"
#include "viture_core.h"

#include <assert.h>
#include <stdlib.h>

static const char *driver_list[] = {"viture"};

//! First supported VITURE device in the prober's list, or NULL.
static struct xrt_prober_device *
find_viture(struct xrt_prober_device **xpdevs, size_t count)
{
	for (size_t i = 0; i < count; i++) {
		struct xrt_prober_device *d = xpdevs[i];
		if (d->bus == XRT_BUS_TYPE_USB && viture_core_supported(d->vendor_id, d->product_id) == 1) {
			return d;
		}
	}
	return NULL;
}

static xrt_result_t
viture_estimate_system(struct xrt_builder *xb, cJSON *config, struct xrt_prober *xp, struct xrt_builder_estimate *estimate)
{
	struct xrt_prober_device **xpdevs = NULL;
	size_t count = 0;
	U_ZERO(estimate);
	xrt_result_t xret = xrt_prober_lock_list(xp, &xpdevs, &count);
	if (xret != XRT_SUCCESS) {
		return xret;
	}
	if (find_viture(xpdevs, count) != NULL) {
		estimate->certain.head = true;
	}
	xret = xrt_prober_unlock_list(xp, &xpdevs);
	assert(xret == XRT_SUCCESS);
	return XRT_SUCCESS;
}

static xrt_result_t
viture_open_system_impl(struct xrt_builder *xb,
                        cJSON *config,
                        struct xrt_prober *xp,
                        struct xrt_tracking_origin *origin,
                        struct xrt_system_devices *xsysd,
                        struct xrt_frame_context *xfctx,
                        struct u_builder_roles_helper *ubrh)
{
	struct xrt_prober_device **xpdevs = NULL;
	size_t count = 0;
	xrt_result_t xret = xrt_prober_lock_list(xp, &xpdevs, &count);
	if (xret != XRT_SUCCESS) {
		return xret;
	}
	struct xrt_prober_device *dev = find_viture(xpdevs, count);
	uint16_t product_id = dev != NULL ? dev->product_id : 0;
	xret = xrt_prober_unlock_list(xp, &xpdevs);
	if (xret != XRT_SUCCESS || dev == NULL) {
		return XRT_ERROR_DEVICE_CREATION_FAILED;
	}

	// The SDK opens the USB device itself (it needs exclusive access: stop xr-driver first).
	struct xrt_device *head = viture_hmd_create(product_id);
	if (head == NULL) {
		return XRT_ERROR_DEVICE_CREATION_FAILED;
	}
	xsysd->xdevs[xsysd->xdev_count++] = head;
	ubrh->head = head;
	return XRT_SUCCESS;
}

static void
viture_destroy(struct xrt_builder *xb)
{
	free(xb);
}

struct xrt_builder *
viture_builder_create(void)
{
	struct u_builder *ub = U_TYPED_CALLOC(struct u_builder);
	ub->base.estimate_system = viture_estimate_system;
	ub->base.open_system = u_builder_open_system_static_roles;
	ub->base.destroy = viture_destroy;
	ub->base.identifier = "viture";
	ub->base.name = "VITURE XR glasses";
	ub->base.driver_identifiers = driver_list;
	ub->base.driver_identifier_count = ARRAY_SIZE(driver_list);
	ub->open_system_static_roles = viture_open_system_impl;
	return &ub->base;
}
