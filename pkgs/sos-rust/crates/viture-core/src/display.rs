//! What Monado needs to render for each VITURE model: per-eye panel and field of view.
//! FOVs are VITURE's published diagonal figures; panels are 16:9 1080p per eye at 60 Hz in 3D
//! side-by-side mode (3840x1080 over HDMI/DisplayPort, left half = left eye).

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Display {
    pub eye_width: u32,
    pub eye_height: u32,
    pub refresh_hz: u32,
    /// Half angles in radians (symmetric frustum).
    pub half_fov_h: f32,
    pub half_fov_v: f32,
}

pub fn diagonal_fov_degrees(market_name: &str) -> f32 {
    match market_name {
        "Beast" => 58.0,
        "Luma Pro" | "Luma Ultra" | "Luma Cyber" => 52.0,
        "Luma" => 50.0,
        "Pro" | "Pro 2" => 46.0,
        _ => 43.0, // "One", "Lite", and anything unknown: the narrowest is the safe default
    }
}

pub fn for_model(market_name: &str) -> Display {
    let (w, h) = (1920.0_f32, 1080.0_f32);
    let half_diag = (diagonal_fov_degrees(market_name) / 2.0).to_radians().tan();
    let d = (w * w + h * h).sqrt();
    Display {
        eye_width: w as u32,
        eye_height: h as u32,
        refresh_hz: 60,
        half_fov_h: (half_diag * w / d).atan(),
        half_fov_v: (half_diag * h / d).atan(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn one_is_43_degrees_diagonal() {
        let d = for_model("One");
        // Recompose the diagonal from the two half angles.
        let diag = ((d.half_fov_h.tan().powi(2) + d.half_fov_v.tan().powi(2)).sqrt()).atan().to_degrees() * 2.0;
        assert!((diag - 43.0).abs() < 0.01, "{diag}");
        assert!(d.half_fov_h > d.half_fov_v); // wide, not tall
        assert_eq!((d.eye_width, d.eye_height, d.refresh_hz), (1920, 1080, 60));
    }

    #[test]
    fn aspect_ratio_is_16_9_in_tangent_space() {
        let d = for_model("Pro");
        assert!((d.half_fov_h.tan() / d.half_fov_v.tan() - 16.0 / 9.0).abs() < 1e-4);
    }

    #[test]
    fn unknown_models_get_the_narrowest_fov() {
        assert_eq!(for_model("Some Future Model"), for_model("One"));
        assert!(for_model("Beast").half_fov_h > for_model("One").half_fov_h);
    }
}
