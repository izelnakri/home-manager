//! Who may pair and use services, as pure functions of time and device state (no D-Bus here, so
//! every rule is unit-tested).
//!
//! The rule: a device can pair only while the *pairing window* is open (the first few minutes
//! after boot, or after `bt-visible`). A device paired during the window is trusted and keeps
//! access afterwards. Anything else is rejected.

use std::time::{Duration, Instant};

/// The pairing window: open from `opened` for `length`. Reopened by `bt-visible` (SIGUSR1).
#[derive(Debug, Clone, Copy)]
pub struct Window {
    opened: Instant,
    length: Duration,
}

impl Window {
    pub fn open_at(now: Instant, length: Duration) -> Self {
        Self { opened: now, length }
    }

    pub fn is_open(&self, now: Instant) -> bool {
        now.saturating_duration_since(self.opened) < self.length
    }
}

/// What BlueZ asks the agent. Mirrors org.bluez.Agent1 (passkeys don't matter: we never
/// display or type one, the phone just confirms "pair with izels-pi4?").
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Request {
    /// Legacy PIN / passkey entry, numeric comparison, or "Just Works" authorization.
    Pair,
    /// A paired device opens a profile (serial console, PAN, HID keyboard, audio).
    UseService,
}

/// The device as BlueZ reports it.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct DeviceState {
    pub paired: bool,
    pub trusted: bool,
    pub blocked: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Decision {
    Accept,
    Reject(&'static str),
}

pub fn decide(request: Request, window_open: bool, device: DeviceState) -> Decision {
    if device.blocked {
        return Decision::Reject("device is blocked");
    }
    match request {
        Request::Pair if window_open => Decision::Accept,
        Request::Pair => Decision::Reject("pairing window closed (run bt-visible on the Pi)"),
        // Trusted devices normally don't even reach the agent; accept them anyway.
        Request::UseService if device.trusted => Decision::Accept,
        Request::UseService if device.paired && window_open => Decision::Accept,
        Request::UseService => Decision::Reject("device not trusted"),
    }
}

/// A device that paired during the window becomes trusted, so it reconnects (and its services
/// are authorized) after the window closes and across reboots.
pub fn should_trust(window_open: bool, device: DeviceState) -> bool {
    window_open && device.paired && !device.trusted && !device.blocked
}

#[cfg(test)]
mod tests {
    use super::*;

    const MIN: Duration = Duration::from_secs(60);

    fn dev(paired: bool, trusted: bool) -> DeviceState {
        DeviceState { paired, trusted, blocked: false }
    }

    #[test]
    fn window_is_open_for_its_length_then_closes() {
        let t0 = Instant::now();
        let w = Window::open_at(t0, 5 * MIN);
        assert!(w.is_open(t0));
        assert!(w.is_open(t0 + 5 * MIN - Duration::from_millis(1)));
        assert!(!w.is_open(t0 + 5 * MIN));
    }

    #[test]
    fn window_tolerates_a_clock_before_opening() {
        let t0 = Instant::now() + MIN;
        let w = Window::open_at(t0, MIN);
        assert!(w.is_open(Instant::now())); // saturating, no panic
    }

    #[test]
    fn pairing_only_while_the_window_is_open() {
        assert_eq!(decide(Request::Pair, true, dev(false, false)), Decision::Accept);
        assert!(matches!(decide(Request::Pair, false, dev(false, false)), Decision::Reject(_)));
    }

    #[test]
    fn trusted_devices_use_services_any_time() {
        assert_eq!(decide(Request::UseService, false, dev(true, true)), Decision::Accept);
    }

    #[test]
    fn untrusted_paired_devices_only_during_the_window() {
        assert_eq!(decide(Request::UseService, true, dev(true, false)), Decision::Accept);
        assert!(matches!(decide(Request::UseService, false, dev(true, false)), Decision::Reject(_)));
    }

    #[test]
    fn strangers_never_use_services() {
        assert!(matches!(decide(Request::UseService, true, dev(false, false)), Decision::Reject(_)));
    }

    #[test]
    fn blocked_devices_are_always_rejected() {
        let blocked = DeviceState { paired: true, trusted: true, blocked: true };
        assert!(matches!(decide(Request::Pair, true, blocked), Decision::Reject(_)));
        assert!(matches!(decide(Request::UseService, true, blocked), Decision::Reject(_)));
        assert!(!should_trust(true, blocked));
    }

    #[test]
    fn trust_is_granted_once_during_the_window() {
        assert!(should_trust(true, dev(true, false)));
        assert!(!should_trust(true, dev(true, true))); // already trusted
        assert!(!should_trust(true, dev(false, false))); // not paired
        assert!(!should_trust(false, dev(true, false))); // window closed
    }
}
