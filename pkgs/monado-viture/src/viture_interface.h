// Copyright 2026, Izel Nakri
// SPDX-License-Identifier: BSL-1.0
/*!
 * @file
 * @brief  VITURE XR glasses driver: a thin Monado device over viture-core (Rust).
 * @ingroup drv_viture
 */
#pragma once

#include "xrt/xrt_compiler.h"
#include "xrt/xrt_defines.h"

#ifdef __cplusplus
extern "C" {
#endif

struct xrt_builder;
struct xrt_device;

//! Builder: claims the head role when VITURE glasses that the SDK supports are on USB.
struct xrt_builder *
viture_builder_create(void);

//! The HMD device for USB product @p product_id; NULL if the glasses can't be opened.
struct xrt_device *
viture_hmd_create(uint16_t product_id);

#ifdef __cplusplus
}
#endif
