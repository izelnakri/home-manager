//! Orientation math: VITURE's North-West-Up frame to OpenXR's, recentering, angular velocity.
//!
//! VITURE (SDK docs): X → North (forward), Y → West (left), Z → Up.
//! OpenXR / Monado:    X → right,         Y → up,         Z → back (forward is -Z).
//! So forward = -Z, left = -X, up = +Y:   (x, y, z)_xr = (-y, z, -x)_nwu.

/// Unit quaternion, Hamilton convention, as Monado's `xrt_quat` (x, y, z, w).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Quat {
    pub x: f32,
    pub y: f32,
    pub z: f32,
    pub w: f32,
}

#[derive(Debug, Clone, Copy, PartialEq, Default)]
pub struct Vec3 {
    pub x: f32,
    pub y: f32,
    pub z: f32,
}

impl Quat {
    pub const IDENTITY: Quat = Quat { x: 0.0, y: 0.0, z: 0.0, w: 1.0 };

    pub fn from_axis_angle(axis: Vec3, radians: f32) -> Quat {
        let (s, c) = (radians / 2.0).sin_cos();
        let n = (axis.x * axis.x + axis.y * axis.y + axis.z * axis.z).sqrt();
        Quat { x: axis.x / n * s, y: axis.y / n * s, z: axis.z / n * s, w: c }
    }

    pub fn conjugate(self) -> Quat {
        Quat { x: -self.x, y: -self.y, z: -self.z, w: self.w }
    }

    pub fn compose(self, o: Quat) -> Quat {
        Quat {
            w: self.w * o.w - self.x * o.x - self.y * o.y - self.z * o.z,
            x: self.w * o.x + self.x * o.w + self.y * o.z - self.z * o.y,
            y: self.w * o.y - self.x * o.z + self.y * o.w + self.z * o.x,
            z: self.w * o.z + self.x * o.y - self.y * o.x + self.z * o.w,
        }
    }

    /// Normalized; `None` for garbage (zero length, NaN) so bad samples are dropped, not used.
    pub fn normalized(self) -> Option<Quat> {
        let n = (self.x * self.x + self.y * self.y + self.z * self.z + self.w * self.w).sqrt();
        (n.is_finite() && n > 1e-6).then(|| Quat { x: self.x / n, y: self.y / n, z: self.z / n, w: self.w / n })
    }

    pub fn rotate(self, v: Vec3) -> Vec3 {
        let p = self.compose(Quat { x: v.x, y: v.y, z: v.z, w: 0.0 }).compose(self.conjugate());
        Vec3 { x: p.x, y: p.y, z: p.z }
    }
}

/// The same physical rotation expressed in OpenXR axes (a change of basis: the vector part
/// transforms like a vector, w stays).
pub fn nwu_to_openxr(q: Quat) -> Quat {
    Quat { x: -q.y, y: q.z, z: -q.x, w: q.w }
}

/// The heading (rotation about up = +Y) part of `q`: its swing-twist "twist" around Y.
pub fn yaw_of(q: Quat) -> Quat {
    Quat { x: 0.0, y: q.y, z: 0.0, w: q.w }.normalized().unwrap_or(Quat::IDENTITY)
}

/// Recentering keeps pitch and roll (they're relative to gravity, which is right) and removes
/// the heading the glasses had at `reference`, so "forward" is where you looked then.
pub fn recenter(reference: Quat, q: Quat) -> Quat {
    yaw_of(reference).conjugate().compose(q)
}

/// World-space angular velocity (rad/s) that turns `from` into `to` in `dt` seconds.
pub fn angular_velocity(from: Quat, to: Quat, dt: f32) -> Vec3 {
    if dt <= 0.0 {
        return Vec3::default();
    }
    let mut d = to.compose(from.conjugate());
    if d.w < 0.0 {
        // Shortest way round.
        d = Quat { x: -d.x, y: -d.y, z: -d.z, w: -d.w };
    }
    let s = (d.x * d.x + d.y * d.y + d.z * d.z).sqrt();
    if s < 1e-9 {
        return Vec3::default();
    }
    let angle = 2.0 * s.atan2(d.w);
    let k = angle / (s * dt);
    Vec3 { x: d.x * k, y: d.y * k, z: d.z * k }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::f32::consts::FRAC_PI_2;

    const NWU_UP: Vec3 = Vec3 { x: 0.0, y: 0.0, z: 1.0 };
    const NWU_WEST: Vec3 = Vec3 { x: 0.0, y: 1.0, z: 0.0 };
    const NWU_NORTH: Vec3 = Vec3 { x: 1.0, y: 0.0, z: 0.0 };
    const XR_FORWARD: Vec3 = Vec3 { x: 0.0, y: 0.0, z: -1.0 };

    fn close(a: Vec3, b: Vec3) -> bool {
        (a.x - b.x).abs() < 1e-4 && (a.y - b.y).abs() < 1e-4 && (a.z - b.z).abs() < 1e-4
    }

    fn same_rotation(a: Quat, b: Quat) -> bool {
        let dot = a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w;
        (dot.abs() - 1.0).abs() < 1e-4
    }

    #[test]
    fn level_and_facing_north_is_identity() {
        assert_eq!(nwu_to_openxr(Quat::IDENTITY), Quat::IDENTITY);
    }

    #[test]
    fn turning_left_is_positive_yaw_in_openxr() {
        // Head turns 90° left: rotation about up (+Z in NWU). Forward must end up pointing left.
        let q = nwu_to_openxr(Quat::from_axis_angle(NWU_UP, FRAC_PI_2));
        assert!(close(q.rotate(XR_FORWARD), Vec3 { x: -1.0, y: 0.0, z: 0.0 }));
    }

    #[test]
    fn looking_up_raises_forward() {
        // Nose up: forward (North) rotates toward Up, i.e. about -West (right-hand rule).
        let q = nwu_to_openxr(Quat::from_axis_angle(Vec3 { x: 0.0, y: -1.0, z: 0.0 }, FRAC_PI_2));
        assert!(close(q.rotate(XR_FORWARD), Vec3 { x: 0.0, y: 1.0, z: 0.0 }));
    }

    #[test]
    fn rolling_right_tilts_up_to_the_right() {
        // Right ear down: about +North (forward axis) in NWU... up goes toward East (= right).
        let q = nwu_to_openxr(Quat::from_axis_angle(NWU_NORTH, FRAC_PI_2));
        assert!(close(q.rotate(Vec3 { x: 0.0, y: 1.0, z: 0.0 }), Vec3 { x: 1.0, y: 0.0, z: 0.0 }));
    }

    #[test]
    fn conversion_is_a_proper_rotation_for_every_axis() {
        // A change of basis maps each NWU axis to its OpenXR counterpart, and preserves composition.
        let a = Quat::from_axis_angle(NWU_WEST, 0.3);
        let b = Quat::from_axis_angle(NWU_UP, -1.1);
        assert!(same_rotation(nwu_to_openxr(a.compose(b)), nwu_to_openxr(a).compose(nwu_to_openxr(b))));
    }

    #[test]
    fn recenter_removes_only_the_heading() {
        let up = Vec3 { x: 0.0, y: 1.0, z: 0.0 };
        let right = Vec3 { x: 1.0, y: 0.0, z: 0.0 };
        let heading = Quat::from_axis_angle(up, 0.7);
        let pitch = Quat::from_axis_angle(right, 0.2);
        let reference = heading.compose(pitch);
        // Looking where we recentered: no heading left, pitch kept.
        assert!(same_rotation(recenter(reference, reference), pitch));
        // Turning 0.1 rad further left from there reads as 0.1 rad of heading.
        let later = Quat::from_axis_angle(up, 0.8).compose(pitch);
        assert!(same_rotation(recenter(reference, later), Quat::from_axis_angle(up, 0.1).compose(pitch)));
    }

    #[test]
    fn yaw_of_a_pure_pitch_is_identity() {
        assert!(same_rotation(yaw_of(Quat::from_axis_angle(Vec3 { x: 1.0, y: 0.0, z: 0.0 }, 0.5)), Quat::IDENTITY));
    }

    #[test]
    fn angular_velocity_of_a_steady_turn() {
        let up = Vec3 { x: 0.0, y: 1.0, z: 0.0 };
        let w = angular_velocity(Quat::IDENTITY, Quat::from_axis_angle(up, 0.05), 0.01); // 5 rad/s
        assert!(close(w, Vec3 { x: 0.0, y: 5.0, z: 0.0 }), "{w:?}");
        // Same rotation with the quaternion sign flipped (q and -q): still the short way.
        let neg = Quat::from_axis_angle(up, 0.05);
        let neg = Quat { x: -neg.x, y: -neg.y, z: -neg.z, w: -neg.w };
        assert!(close(angular_velocity(Quat::IDENTITY, neg, 0.01), w));
        assert_eq!(angular_velocity(Quat::IDENTITY, Quat::IDENTITY, 0.01), Vec3::default());
        assert_eq!(angular_velocity(Quat::IDENTITY, neg, 0.0), Vec3::default());
    }

    #[test]
    fn garbage_samples_are_rejected() {
        assert!(Quat { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }.normalized().is_none());
        assert!(Quat { x: f32::NAN, y: 0.0, z: 0.0, w: 1.0 }.normalized().is_none());
        let n = Quat { x: 0.0, y: 0.0, z: 0.0, w: 2.0 }.normalized().unwrap();
        assert_eq!(n, Quat::IDENTITY);
    }
}
