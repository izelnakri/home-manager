//! Who may pair and use services, as pure functions of time and device state (no D-Bus here, so
//! every rule is unit-tested).
//!
//! The rules:
//! * A phone/computer pairs when a human ACCEPTS it on the Pi: it shows "Pair <name>? <code>"
//!   (MHS screen, desktop notification), the phone shows the same code, SUPER+Y / `bt-accept`
//!   accepts within the agent's timeout. No window needed, and nobody nearby can pair unseen.
//! * Without anyone to accept (no screen/keyboard yet), the short *window* after boot (or after
//!   `bt-visible`) accepts pairing as before ("Just Works").
//! * A device paired either way becomes trusted and keeps access. Anything else is rejected.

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

/// What BlueZ asks the agent. Mirrors org.bluez.Agent1.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Request {
    /// Legacy PIN / passkey entry (old devices): only inside the window.
    Pair,
    /// Numeric comparison ("does 123456 match?") or Just Works authorization from a phone or
    /// computer: inside the window, or once a human accepted it on the Pi.
    Confirm,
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
    /// Show the prompt on the Pi and wait for a human to accept (or time out).
    AskHuman,
    Reject(&'static str),
}

/// `approved`: a human accepted this device on the Pi (this pairing attempt).
pub fn decide(request: Request, window_open: bool, approved: bool, device: DeviceState) -> Decision {
    if device.blocked {
        return Decision::Reject("device is blocked");
    }
    match request {
        Request::Pair if window_open => Decision::Accept,
        Request::Pair => Decision::Reject("legacy pairing only in the window (bt-visible on the Pi)"),
        Request::Confirm if window_open || approved => Decision::Accept,
        Request::Confirm => Decision::AskHuman,
        // Trusted devices normally don't even reach the agent; accept them anyway.
        Request::UseService if device.trusted => Decision::Accept,
        Request::UseService if device.paired && (window_open || approved) => Decision::Accept,
        Request::UseService => Decision::Reject("device not trusted"),
    }
}

/// A device that paired in the window, or that a human accepted, becomes trusted: it reconnects
/// (and its services are authorized) any time, across reboots.
pub fn should_trust(window_open: bool, approved: bool, device: DeviceState) -> bool {
    (window_open || approved) && device.paired && !device.trusted && !device.blocked
}

/// How long the Pi waits for a human to accept (BlueZ cancels the agent call at ~30 s).
pub const ASK_TIMEOUT: Duration = Duration::from_secs(25);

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
        let w = Window::open_at(t0, 2 * MIN);
        assert!(w.is_open(t0));
        assert!(w.is_open(t0 + 2 * MIN - Duration::from_millis(1)));
        assert!(!w.is_open(t0 + 2 * MIN));
    }

    #[test]
    fn window_tolerates_a_clock_before_opening() {
        let t0 = Instant::now() + MIN;
        let w = Window::open_at(t0, MIN);
        assert!(w.is_open(Instant::now())); // saturating, no panic
    }

    #[test]
    fn open_pairing_is_a_window_that_stays_open() {
        // sos.bluetooth.access.openPairing (the unlock system): --window 3153600000 (100 years).
        let t0 = Instant::now();
        let w = Window::open_at(t0, Duration::from_secs(3_153_600_000));
        assert!(w.is_open(t0 + Duration::from_secs(10 * 365 * 24 * 3600)));
        let any_phone = dev(false, false);
        assert_eq!(decide(Request::Confirm, w.is_open(t0), false, any_phone), Decision::Accept);
        assert_eq!(decide(Request::Pair, w.is_open(t0), false, any_phone), Decision::Accept);
        assert!(should_trust(w.is_open(t0), false, dev(true, false)));
    }

    #[test]
    fn phones_pair_any_time_once_a_human_accepts() {
        // Window closed: ask, then accept only after the human said yes.
        assert_eq!(decide(Request::Confirm, false, false, dev(false, false)), Decision::AskHuman);
        assert_eq!(decide(Request::Confirm, false, true, dev(false, false)), Decision::Accept);
        // Window open: no question (headless first pairing).
        assert_eq!(decide(Request::Confirm, true, false, dev(false, false)), Decision::Accept);
    }

    #[test]
    fn legacy_pairing_only_in_the_window() {
        assert_eq!(decide(Request::Pair, true, false, dev(false, false)), Decision::Accept);
        assert!(matches!(decide(Request::Pair, false, true, dev(false, false)), Decision::Reject(_)));
    }

    #[test]
    fn trusted_devices_use_services_any_time() {
        assert_eq!(decide(Request::UseService, false, false, dev(true, true)), Decision::Accept);
    }

    #[test]
    fn untrusted_paired_devices_only_in_the_window_or_once_accepted() {
        assert_eq!(decide(Request::UseService, true, false, dev(true, false)), Decision::Accept);
        assert_eq!(decide(Request::UseService, false, true, dev(true, false)), Decision::Accept);
        assert!(matches!(decide(Request::UseService, false, false, dev(true, false)), Decision::Reject(_)));
    }

    #[test]
    fn strangers_never_use_services() {
        assert!(matches!(decide(Request::UseService, true, true, dev(false, false)), Decision::Reject(_)));
    }

    #[test]
    fn blocked_devices_are_always_rejected() {
        let blocked = DeviceState { paired: true, trusted: true, blocked: true };
        assert!(matches!(decide(Request::Pair, true, true, blocked), Decision::Reject(_)));
        assert!(matches!(decide(Request::Confirm, true, true, blocked), Decision::Reject(_)));
        assert!(matches!(decide(Request::UseService, true, true, blocked), Decision::Reject(_)));
        assert!(!should_trust(true, true, blocked));
    }

    #[test]
    fn trust_after_the_window_or_a_human_accept() {
        assert!(should_trust(true, false, dev(true, false)));
        assert!(should_trust(false, true, dev(true, false))); // accepted on the Pi
        assert!(!should_trust(true, true, dev(true, true))); // already trusted
        assert!(!should_trust(true, true, dev(false, false))); // not paired
        assert!(!should_trust(false, false, dev(true, false))); // neither
    }
}
