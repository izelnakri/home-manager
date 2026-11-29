# Monado (nixpkgs) + a VITURE XR glasses driver ("viture"): head tracking via VITURE's SDK through
# viture-core (Rust, ../pi4-rust). Monado itself has no VITURE driver (it has xreal_air, rokid).
#
#   pkgs.callPackage ./pkgs/monado-viture { }                 # full Monado (desktop/laptop)
#   pkgs.callPackage ./pkgs/monado-viture { withHeavyInputs = false; }  # Pi: no camera/hand-tracking/
#                                                             # Lighthouse stacks (OpenCV, ONNX...)
#
# Runtime: $VITURE_SDK_PATH overrides the SDK location; VITURE_SBS=0 keeps the glasses in 2D;
# VITURE_LOG=debug. The VITURE builder claims the head when glasses are on USB (vendor 35ca).
{ lib, monado, callPackage, withHeavyInputs ? true }:
let
  xr-linux-driver = callPackage ../xr-linux-driver.nix { };
  viture-core = callPackage ../pi4-rust { vitureSdk = xr-linux-driver; };
  # Monado's heavy optional inputs; its CMake turns the matching features off when absent.
  heavy = [ "opencv" "onnxruntime" "librealsense" "libsurvive" "libuvc" "gstreamer" "gst-plugins-base" "libv4l" "SDL2" ];
  isHeavy = p: lib.any (h: lib.hasPrefix h (p.pname or "")) heavy;
in
monado.overrideAttrs (old: {
  pname = "monado-viture";

  buildInputs = if withHeavyInputs then old.buildInputs else lib.filter (p: !isHeavy p) old.buildInputs;

  postPatch = (old.postPatch or "") + ''
    install -Dm644 ${./src/viture_hmd.c} src/xrt/drivers/viture/viture_hmd.c
    install -Dm644 ${./src/viture_interface.h} src/xrt/drivers/viture/viture_interface.h
    install -Dm644 ${./src/target_builder_viture.c} src/xrt/targets/common/target_builder_viture.c

    # Driver option + generated XRT_BUILD_DRIVER_VITURE define.
    substituteInPlace CMakeLists.txt \
      --replace-fail 'option(XRT_BUILD_DRIVER_SIMULATED "Enable simulated driver" ON)' \
        'option(XRT_BUILD_DRIVER_SIMULATED "Enable simulated driver" ON)
    option(XRT_BUILD_DRIVER_VITURE "Enable VITURE XR glasses driver (viture-core)" ON)' \
      --replace-fail '	"XREAL_AIR"' '	"XREAL_AIR"
    	"VITURE"'

    # drv_viture: the C device + the Rust static library (and what Rust's std needs).
    substituteInPlace src/xrt/drivers/CMakeLists.txt \
      --replace-fail 'if(XRT_BUILD_DRIVER_ROKID)' 'if(XRT_BUILD_DRIVER_VITURE)
    	add_library(drv_viture STATIC viture/viture_hmd.c viture/viture_interface.h)
    	target_include_directories(drv_viture PUBLIC ''${CMAKE_CURRENT_SOURCE_DIR} ${viture-core}/include)
    	target_link_libraries(drv_viture PRIVATE xrt-interfaces aux_util aux_math aux_os
    		PUBLIC ${viture-core}/lib/libviture_core.a dl pthread m rt)
    	list(APPEND ENABLED_HEADSET_DRIVERS viture)
    endif()

    if(XRT_BUILD_DRIVER_ROKID)'

    cat >> src/xrt/targets/common/CMakeLists.txt <<'EOF'

    if(XRT_BUILD_DRIVER_VITURE)
    	target_sources(target_lists PRIVATE target_builder_viture.c)
    	target_link_libraries(target_lists PRIVATE drv_viture)
    endif()
    EOF

    # Register the builder ahead of the legacy prober (which would claim nothing for 35ca anyway).
    substituteInPlace src/xrt/targets/common/target_lists.c \
      --replace-fail '#ifdef XRT_BUILD_DRIVER_XREAL_AIR
    #include "xreal_air/xreal_air_interface.h"' '#ifdef XRT_BUILD_DRIVER_VITURE
    #include "viture/viture_interface.h"
    #endif

    #ifdef XRT_BUILD_DRIVER_XREAL_AIR
    #include "xreal_air/xreal_air_interface.h"' \
      --replace-fail '#ifdef XRT_BUILD_DRIVER_XREAL_AIR
        xreal_air_builder_create,' '#ifdef XRT_BUILD_DRIVER_VITURE
        viture_builder_create,
    #endif

    #ifdef XRT_BUILD_DRIVER_XREAL_AIR
        xreal_air_builder_create,'
  '';

  passthru = (old.passthru or { }) // { inherit viture-core xr-linux-driver; };

  meta = old.meta // {
    description = "Monado OpenXR runtime with a VITURE XR glasses driver";
  };
})
