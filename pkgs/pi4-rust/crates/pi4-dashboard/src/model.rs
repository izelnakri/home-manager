//! What the dashboard shows: one plain snapshot, filled by `collect`, drawn by `view`.

/// Wall-clock time, already in the local time zone.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Clock {
    pub hour: u8,
    pub minute: u8,
    pub second: u8,
    pub weekday: u8, // 0 = Sunday
    pub day: u8,
    pub month: u8, // 1..=12
    pub year: i32,
}

#[derive(Clone, Debug, Default)]
pub struct Cpu {
    pub usage_pct: f32,
    pub load1: f32,
    pub temp_c: Option<f32>,
    pub freq_mhz: Option<u32>,
    /// The Pi's firmware saw the supply voltage drop (bad power supply / cable).
    pub undervoltage: bool,
}

#[derive(Clone, Debug, Default)]
pub struct Gpu {
    pub busy_pct: Option<f32>,
    /// Connected display outputs, e.g. "HDMI-A-1".
    pub outputs: Vec<String>,
}

#[derive(Clone, Debug, Default)]
pub struct Usage {
    pub used: u64,
    pub total: u64,
}

#[derive(Clone, Debug, Default)]
pub struct Disk {
    pub space: Usage,
    pub read_bps: f64,
    pub write_bps: f64,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub enum LinkKind {
    #[default]
    None,
    Wifi,
    Wired,
}

/// The primary network link, in the spirit of the status-bar script:
/// "SSID (signal%) [↑tx ↓rx]".
#[derive(Clone, Debug, Default)]
pub struct Net {
    pub kind: LinkKind,
    pub name: String, // SSID or connection name
    pub signal_pct: Option<u8>,
    pub freq_mhz: Option<u32>,
    pub bitrate_mbps: Option<u32>,
    pub ip: Option<String>,
    pub tx_bps: f64,
    pub rx_bps: f64,
    pub tailscale_ip: Option<String>,
    /// The Pi's own Wi-Fi network when it's on (pi4-netd): "izels-pi4 · 10.42.4.1 · ch 36, sharing".
    pub hotspot: Option<String>,
}

/// A Bluetooth pairing request waiting for a human on the Pi (bt-access): shown big, so the code
/// can be compared with the phone's and accepted with SUPER+Y.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Pairing {
    pub name: String,
    /// The 6-digit code the phone shows too; empty for devices without a display.
    pub code: String,
    pub secs_left: u64,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct BtDevice {
    pub name: String,
    pub battery_pct: Option<u8>,
}

#[derive(Clone, Debug, Default)]
pub struct Bluetooth {
    pub present: bool,
    pub powered: bool,
    pub discoverable: bool,
    pub alias: String,
    pub paired: usize,
    pub connected: Vec<BtDevice>,
}

/// One person: all their login sessions folded together.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct User {
    pub name: String,
    pub sessions: usize,
    /// How they're in, e.g. ["desktop", "ssh", "bt"].
    pub kinds: Vec<String>,
    /// Unix seconds of the earliest session start.
    pub first_login: u64,
    /// Unix seconds of the latest input in any of their sessions.
    pub last_active: u64,
    /// Their desktop shows the lock screen (hyprlock/swaylock running).
    pub locked: bool,
    pub uid: u32,
    /// The last command line they typed in a shell (first line, trimmed), if known.
    pub last_command: Option<String>,
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub enum Charge {
    Charging,
    Discharging,
    Full,
    /// Plugged in but not charging (charge limit, or the charger can't keep up).
    NotCharging,
    #[default]
    Unknown,
}

/// The machine's own battery (laptop, phone). None on mains-only machines like the Pi.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Battery {
    pub percent: f32,
    pub state: Charge,
    /// Until empty (discharging) or full (charging), from the current power draw.
    pub time_left_s: Option<u64>,
    pub power_w: Option<f32>,
    /// Capacity left vs. new (energy_full / energy_full_design).
    pub health_pct: Option<f32>,
}

/// The charts behind the cards: recent samples, oldest first, each 0..=100 (throughputs are
/// scaled to their recent peak, so a quiet link stays a flat line instead of noise).
#[derive(Clone, Debug, Default)]
pub struct Charts {
    pub cpu: Vec<f32>,
    pub gpu: Vec<f32>,
    pub mem: Vec<f32>,
    /// Used space (%), with read and write throughput on their own shared scale.
    pub disk: Vec<f32>,
    pub disk_read: Vec<f32>,
    pub disk_write: Vec<f32>,
    pub net_rx: Vec<f32>,
    pub net_tx: Vec<f32>,
    pub battery: Vec<f32>,
}

/// How a remote device's traffic reaches this machine, best first.
#[derive(Clone, Debug, Default, PartialEq)]
pub enum Route {
    /// On this machine's own hotspot: one radio hop.
    Hotspot,
    /// Same local network (via its router/access point).
    Lan,
    /// Tailscale peer-to-peer across the internet.
    Direct,
    /// Through a Tailscale relay (region code, or "peer" for a peer relay): slowest.
    Relay(String),
    #[default]
    Unknown,
}

impl Route {
    pub fn rank(&self) -> u8 {
        match self {
            Route::Hotspot => 0,
            Route::Lan => 1,
            Route::Direct => 2,
            Route::Relay(_) => 3,
            Route::Unknown => 4,
        }
    }
    pub fn word(&self) -> String {
        match self {
            Route::Hotspot => "hotspot".into(),
            Route::Lan => "lan".into(),
            Route::Direct => "direct".into(),
            Route::Relay(r) => format!("relay {r}"),
            Route::Unknown => "?".into(),
        }
    }
}

/// A device using this machine over the network right now (see links.rs).
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Link {
    pub name: String,
    /// What it uses here: "moonlight", "vnc", "ssh", ":5173" (a dev server's port)...
    pub apps: Vec<String>,
    pub route: Route,
    /// Round trip in milliseconds (Tailscale ping, or the TCP connection's own estimate).
    pub rtt_ms: Option<f32>,
    /// What this machine sends it / receives from it (Tailscale peers only).
    pub tx_bps: f64,
    pub rx_bps: f64,
    pub tailscale: bool,
}

#[derive(Clone, Debug, Default)]
pub struct Snapshot {
    pub name: String,
    pub now_unix: u64,
    pub clock: Clock,
    pub uptime_s: u64,
    pub cpu: Cpu,
    pub mem: Usage,
    pub gpu: Gpu,
    pub disk: Disk,
    pub net: Net,
    pub bt: Bluetooth,
    pub users: Vec<User>,
    pub links: Vec<Link>,
    pub pairing: Option<Pairing>,
    pub battery: Option<Battery>,
    /// Supply voltage sensor (the Pi's): Some(true) = fine, Some(false) = undervoltage.
    pub power_ok: Option<bool>,
    pub charts: Charts,
}

impl Snapshot {
    /// Fixed sample data: the README screenshot and the render tests.
    pub fn demo() -> Snapshot {
        let now = 1_796_000_000;
        let wave = |f: f32, lo: f32, hi: f32| -> Vec<f32> {
            (0..48)
                .map(|i| lo + (hi - lo) * (0.5 + 0.5 * (i as f32 / f).sin() * (i as f32 / (f * 2.7)).cos()))
                .collect()
        };
        Snapshot {
            charts: Charts {
                cpu: wave(4.0, 8.0, 40.0),
                gpu: wave(9.0, 0.0, 12.0),
                mem: (0..48).map(|i| 17.0 + i as f32 * 0.04).collect(),
                disk: (0..48).map(|i| 10.2 + i as f32 * 0.02).collect(),
                disk_read: wave(6.0, 0.0, 45.0),
                disk_write: wave(4.0, 5.0, 70.0),
                net_rx: wave(5.0, 5.0, 95.0),
                net_tx: wave(7.0, 2.0, 20.0),
                battery: (0..48).map(|i| 52.0 + i as f32 * 0.6).collect(),
            },
            battery: Some(Battery {
                percent: 81.0,
                state: Charge::Charging,
                time_left_s: Some(38 * 60),
                power_w: Some(18.5),
                health_pct: Some(94.0),
            }),
            power_ok: None,
            name: "izels-pi4".into(),
            now_unix: now,
            clock: Clock { hour: 14, minute: 32, second: 7, weekday: 0, day: 29, month: 11, year: 2026 },
            uptime_s: 3 * 86_400 + 4 * 3_600,
            cpu: Cpu { usage_pct: 23.0, load1: 0.42, temp_c: Some(49.6), freq_mhz: Some(1500), undervoltage: false },
            mem: Usage { used: 1_480 << 20, total: 7_812 << 20 },
            gpu: Gpu { busy_pct: Some(4.0), outputs: vec!["HDMI-A-1".into()] },
            disk: Disk { space: Usage { used: 6_100 << 20, total: 57_300 << 20 }, read_bps: 0.0, write_bps: 48_000.0 },
            net: Net {
                kind: LinkKind::Wifi,
                name: "home-5G".into(),
                signal_pct: Some(72),
                freq_mhz: Some(5180),
                bitrate_mbps: Some(433),
                ip: Some("192.168.1.20".into()),
                tx_bps: 12_400.0,
                rx_bps: 340_000.0,
                tailscale_ip: Some("100.101.7.12".into()),
                hotspot: Some("hotspot izels-pi4 · 10.42.4.1 · ch 36, sharing".into()),
            },
            bt: Bluetooth {
                present: true,
                powered: true,
                discoverable: true,
                alias: "izels-pi4".into(),
                paired: 3,
                connected: vec![
                    BtDevice { name: "JBL Tune Beam 2".into(), battery_pct: Some(80) },
                    BtDevice { name: "Bluetooth 5.1 Keyboard".into(), battery_pct: None },
                ],
            },
            pairing: None,
            links: vec![
                Link {
                    name: "omnibook".into(),
                    apps: vec!["moonlight".into(), "ssh".into()],
                    route: Route::Hotspot,
                    rtt_ms: Some(3.8),
                    tx_bps: 1_150_000.0,
                    rx_bps: 21_000.0,
                    tailscale: true,
                },
                Link {
                    name: "fairphone6".into(),
                    apps: vec!["vnc".into(), "ssh".into()],
                    route: Route::Relay("mad".into()),
                    rtt_ms: Some(52.0),
                    tx_bps: 96_000.0,
                    rx_bps: 2_000.0,
                    tailscale: true,
                },
            ],
            users: vec![
                User {
                    name: "izelnakri".into(),
                    sessions: 3,
                    kinds: vec!["desktop".into(), "ssh".into(), "bt".into()],
                    first_login: now - 5 * 3_600 - 20 * 60,
                    last_active: now - 40,
                    locked: false,
                    uid: 1000,
                    last_command: Some("nixos-rebuild switch --flake .#izels-pi4-cross --target-host izels-pi4".into()),
                },
                User {
                    name: "guest".into(),
                    sessions: 1,
                    kinds: vec!["ssh".into()],
                    first_login: now - 25 * 60,
                    last_active: now - 12 * 60,
                    locked: false,
                    uid: 1001,
                    last_command: Some("htop".into()),
                },
            ],
        }
    }
}
