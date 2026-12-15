//! Reads the machine's state: /proc and /sys for counters, D-Bus (logind, NetworkManager,
//! BlueZ) for sessions, Wi-Fi and Bluetooth; remote links in links.rs. No subprocesses. Rates (CPU %, disk and network
//! throughput, GPU busy) come from the difference between two samples, kept in `Sampler`.
//!
//! Parsers are pure functions over the file contents (tested below); the D-Bus helpers return
//! `None`/empty when a service is absent, so the dashboard works on any machine.

use std::collections::{BTreeMap, HashMap};
use std::ffi::CString;
use std::fs;
use std::time::Instant;

use zbus::zvariant::{OwnedObjectPath, OwnedValue};
use zbus::Connection;

use crate::fmt;
use crate::model::*;

// ---- /proc and /sys parsers ---------------------------------------------------------------

/// (busy, total) jiffies from the first line of /proc/stat.
pub fn parse_cpu_times(stat: &str) -> Option<(u64, u64)> {
    let line = stat.lines().find(|l| l.starts_with("cpu "))?;
    let v: Vec<u64> = line.split_whitespace().skip(1).filter_map(|x| x.parse().ok()).collect();
    if v.len() < 4 {
        return None;
    }
    let total: u64 = v.iter().take(8).sum(); // user..steal; guest is already in user
    let idle = v[3] + v.get(4).copied().unwrap_or(0); // idle + iowait
    Some((total - idle, total))
}

/// (used, total) bytes; "used" = total - MemAvailable, like the tmux memory script.
pub fn parse_meminfo(s: &str) -> Option<Usage> {
    let kb =
        |key: &str| -> Option<u64> { s.lines().find(|l| l.starts_with(key))?.split_whitespace().nth(1)?.parse().ok() };
    let total = kb("MemTotal:")?;
    let avail = kb("MemAvailable:")?;
    Some(Usage { used: (total - avail.min(total)) * 1024, total: total * 1024 })
}

/// Sectors (read, written) of one disk from /proc/diskstats.
pub fn parse_diskstats(s: &str, disk: &str) -> Option<(u64, u64)> {
    s.lines()
        .map(|l| l.split_whitespace().collect::<Vec<_>>())
        .find(|f| f.get(2) == Some(&disk))
        .and_then(|f| Some((f.get(5)?.parse().ok()?, f.get(9)?.parse().ok()?)))
}

/// The whole disk behind a partition: mmcblk0p2 -> mmcblk0, nvme0n1p1 -> nvme0n1, sda2 -> sda.
pub fn disk_of(partition: &str) -> String {
    let dev = partition.trim_start_matches("/dev/");
    if let Some(i) = dev.rfind('p') {
        let (head, tail) = dev.split_at(i);
        if (head.starts_with("mmcblk") || head.starts_with("nvme") || head.starts_with("loop"))
            && tail.len() > 1
            && tail[1..].bytes().all(|b| b.is_ascii_digit())
        {
            return head.into();
        }
    }
    dev.trim_end_matches(|c: char| c.is_ascii_digit()).into()
}

/// The block device mounted at `/`, from /proc/self/mountinfo.
pub fn parse_root_source(mountinfo: &str) -> Option<String> {
    mountinfo.lines().find_map(|l| {
        let (pre, post) = l.split_once(" - ")?;
        if pre.split_whitespace().nth(4)? != "/" {
            return None;
        }
        let src = post.split_whitespace().nth(1)?;
        src.starts_with("/dev/").then(|| src.to_string())
    })
}

/// v3d's gpu_stats: (timestamp ns, summed busy ns over all queues).
pub fn parse_gpu_stats(s: &str) -> Option<(u64, u64)> {
    let mut ts = None;
    let mut busy = 0u64;
    for l in s.lines().skip(1) {
        let f: Vec<&str> = l.split_whitespace().collect();
        if f.len() >= 4 {
            ts = f[1].parse().ok().or(ts);
            busy += f[3].parse::<u64>().unwrap_or(0);
        }
    }
    Some((ts?, busy))
}

/// KEY=value lines of a sysfs `uevent` file (POWER_SUPPLY_* for batteries).
pub fn parse_uevent(s: &str) -> HashMap<String, String> {
    s.lines().filter_map(|l| l.split_once('=')).map(|(k, v)| (k.to_string(), v.trim().to_string())).collect()
}

/// A battery from its uevent, if it is one of the machine's own: not a mouse or headset
/// battery (SCOPE=Device), not a charger.
pub fn parse_battery(u: &HashMap<String, String>) -> Option<Battery> {
    let get = |k: &str| u.get(&format!("POWER_SUPPLY_{k}"));
    let num = |k: &str| get(k).and_then(|v| v.parse::<f64>().ok());
    if get("TYPE").map(String::as_str) != Some("Battery") || get("SCOPE").map(String::as_str) == Some("Device") {
        return None;
    }
    if get("PRESENT").map(String::as_str) == Some("0") {
        return None;
    }
    // Energy (µWh, µW) or charge (µAh, µA) counters, whichever the battery reports.
    let (now, full, design, rate) = match num("ENERGY_NOW") {
        Some(e) => (Some(e), num("ENERGY_FULL"), num("ENERGY_FULL_DESIGN"), num("POWER_NOW")),
        None => (num("CHARGE_NOW"), num("CHARGE_FULL"), num("CHARGE_FULL_DESIGN"), num("CURRENT_NOW")),
    };
    let percent = num("CAPACITY").or_else(|| Some(now? / full? * 100.0)).map(|p| p.clamp(0.0, 100.0) as f32)?;
    let state = match get("STATUS").map(String::as_str) {
        Some("Charging") => Charge::Charging,
        Some("Discharging") => Charge::Discharging,
        Some("Full") => Charge::Full,
        Some("Not charging") => Charge::NotCharging,
        _ => Charge::Unknown,
    };
    let rate = rate.map(f64::abs).filter(|r| *r > 0.0);
    let time_left_s = match (state, now, full, rate) {
        (Charge::Discharging, Some(n), _, Some(r)) => Some(n / r * 3600.0),
        (Charge::Charging, Some(n), Some(f), Some(r)) => Some((f - n).max(0.0) / r * 3600.0),
        _ => None,
    }
    .map(|s| s as u64);
    let power_w = match num("ENERGY_NOW") {
        Some(_) => rate.map(|p| (p / 1e6) as f32),
        None => rate.zip(num("VOLTAGE_NOW")).map(|(i, v)| (i * v / 1e12) as f32),
    };
    let health_pct = full.zip(design).filter(|(_, d)| *d > 0.0).map(|(f, d)| (f / d * 100.0).min(100.0) as f32);
    Some(Battery { percent, state, time_left_s, power_w, health_pct })
}

/// The machine's battery (the first one, by name: BAT0 before BAT1).
fn battery() -> Option<Battery> {
    let mut dirs: Vec<_> = fs::read_dir("/sys/class/power_supply").ok()?.flatten().map(|e| e.path()).collect();
    dirs.sort();
    dirs.iter().find_map(|d| parse_battery(&parse_uevent(&read(&d.join("uevent").to_string_lossy())?)))
}

/// bt-access's waiting pairing request ("<code>\t<name>\t<deadline unix s>"), if still current.
pub fn parse_pending(s: &str, now_unix: u64) -> Option<Pairing> {
    let mut it = s.trim_end_matches('\n').splitn(3, '\t');
    let code = it.next()?.to_string();
    let name = it.next()?.to_string();
    let deadline: u64 = it.next()?.trim().parse().ok()?;
    (deadline > now_unix).then(|| Pairing { name, code, secs_left: deadline - now_unix })
}

/// sos-netd's state ("share 36 ...", "fallback - ...", "radio - ...", "off ...") as the Wi-Fi
/// card's hotspot line; None while the hotspot is off.
pub fn hotspot_line(state: &str, ssid: &str, ip: &str) -> Option<String> {
    let mut w = state.split_whitespace();
    match (w.next()?, w.next()) {
        ("share", Some(ch)) => Some(format!("hotspot {ssid} · {ip} · ch {ch}, sharing")),
        ("fallback", _) => Some(format!("hotspot {ssid} · {ip} (no other network)")),
        ("radio", _) => Some(format!("hotspot {ssid} · {ip} · sharing Ethernet")),
        _ => None,
    }
}

/// Seconds since boot from /proc/uptime.
pub fn parse_uptime(s: &str) -> u64 {
    s.split_whitespace().next().and_then(|x| x.parse::<f64>().ok()).unwrap_or(0.0) as u64
}

fn read(path: &str) -> Option<String> {
    fs::read_to_string(path).ok()
}

fn read_num<T: std::str::FromStr>(path: &str) -> Option<T> {
    read(path)?.trim().parse().ok()
}

/// Mounted size of a filesystem (used = total - available to unprivileged users, like df).
fn statvfs(path: &str) -> Option<Usage> {
    let c = CString::new(path).ok()?;
    let mut st: libc::statvfs = unsafe { std::mem::zeroed() };
    // SAFETY: valid C string and an out-pointer to a zeroed struct of the right type.
    if unsafe { libc::statvfs(c.as_ptr(), &mut st) } != 0 {
        return None;
    }
    let f = st.f_frsize as u64;
    let total = st.f_blocks as u64 * f;
    Some(Usage { used: total - st.f_bavail as u64 * f, total })
}

/// IPv4 address of an interface (getifaddrs).
fn ipv4_of(ifname: &str) -> Option<String> {
    let mut list: *mut libc::ifaddrs = std::ptr::null_mut();
    // SAFETY: getifaddrs fills `list`; we walk it read-only and free it once.
    unsafe {
        if libc::getifaddrs(&mut list) != 0 {
            return None;
        }
        let mut found = None;
        let mut p = list;
        while !p.is_null() {
            let ifa = &*p;
            if !ifa.ifa_addr.is_null()
                && (*ifa.ifa_addr).sa_family as i32 == libc::AF_INET
                && std::ffi::CStr::from_ptr(ifa.ifa_name).to_bytes() == ifname.as_bytes()
            {
                let sin = &*(ifa.ifa_addr as *const libc::sockaddr_in);
                found = Some(std::net::Ipv4Addr::from(u32::from_be(sin.sin_addr.s_addr)).to_string());
                break;
            }
            p = ifa.ifa_next;
        }
        libc::freeifaddrs(list);
        found
    }
}

/// Local wall-clock time of a unix timestamp (honours /etc/localtime and $TZ).
pub fn local_clock(unix: u64) -> Clock {
    let t = unix as libc::time_t;
    let mut tm: libc::tm = unsafe { std::mem::zeroed() };
    // SAFETY: localtime_r writes only into `tm`.
    unsafe { libc::localtime_r(&t, &mut tm) };
    Clock {
        hour: tm.tm_hour as u8,
        minute: tm.tm_min as u8,
        second: tm.tm_sec as u8,
        weekday: tm.tm_wday as u8,
        day: tm.tm_mday as u8,
        month: (tm.tm_mon + 1) as u8,
        year: tm.tm_year + 1900,
    }
}

// ---- sessions ------------------------------------------------------------------------------

/// One logind session, as far as the dashboard cares.
#[derive(Clone, Debug, Default)]
pub struct Session {
    pub user: String,
    pub uid: u32,
    pub locked: bool,
    pub class: String,
    pub kind: String,
    pub started: u64,
    pub last_active: u64,
}

/// How someone is in, from logind's view of the session.
pub fn session_kind(service: &str, tty: &str, remote: bool, kind: &str) -> String {
    if remote || service == "sshd" {
        "ssh".into()
    } else if kind == "wayland" || kind == "x11" || tty == "tty1" {
        "desktop".into()
    } else if tty.starts_with("pts/") {
        "bt".into() // a local pty login with no sshd: the Bluetooth serial console (bt-access)
    } else if tty.starts_with("ttyS") || tty.starts_with("ttyAMA") {
        "serial".into()
    } else if tty.starts_with("tty") {
        "console".into()
    } else {
        "other".into()
    }
}

/// Fold sessions per user: count, kinds, earliest start, latest activity. The user's own
/// service manager (class "manager", from lingering) isn't someone logged in: skipped.
pub fn fold_users(sessions: &[Session]) -> Vec<User> {
    let mut by: BTreeMap<&str, User> = BTreeMap::new();
    for s in sessions.iter().filter(|s| !s.class.starts_with("manager") && !s.user.is_empty()) {
        let u = by.entry(&s.user).or_insert_with(|| User {
            name: s.user.clone(),
            uid: s.uid,
            first_login: u64::MAX,
            ..Default::default()
        });
        u.sessions += 1;
        if !u.kinds.contains(&s.kind) {
            u.kinds.push(s.kind.clone());
        }
        u.first_login = u.first_login.min(s.started);
        u.last_active = u.last_active.max(s.last_active);
        u.locked |= s.locked;
    }
    let mut users: Vec<User> = by.into_values().collect();
    users.sort_by(|a, b| b.last_active.cmp(&a.last_active).then(a.name.cmp(&b.name)));
    users
}

/// Where the shells' preexec hook (modules/raspberry-pi/mhs-screen.nix) leaves each user's
/// latest command line: /run/sos-dashboard/last/<user>, RAM only.
pub const LAST_COMMAND_DIR: &str = "/run/sos-dashboard/last";

/// A command line as the dashboard shows it: first line, whitespace collapsed, at most 160
/// characters (the screen truncates further to fit).
pub fn clean_command(raw: &str) -> Option<String> {
    let line = raw.lines().map(str::trim).find(|l| !l.is_empty())?;
    let mut out = line.split_whitespace().collect::<Vec<_>>().join(" ");
    if let Some((i, _)) = out.char_indices().nth(160) {
        out.truncate(i);
    }
    Some(out)
}

/// The user's last command, only if the file really is theirs (the directory is shared, like
/// /tmp: anyone could create a file named after someone else).
fn last_command(dir: &str, user: &str, uid: u32) -> Option<String> {
    use std::os::unix::fs::MetadataExt;
    if user.contains('/') || user.starts_with('.') {
        return None;
    }
    let path = format!("{dir}/{user}");
    let meta = fs::symlink_metadata(&path).ok()?;
    if !meta.is_file() || meta.uid() != uid || meta.len() > 4096 {
        return None;
    }
    clean_command(&fs::read_to_string(path).ok()?)
}

/// Users whose screen is locked: a lock screen process runs as them.
fn locked_uids() -> std::collections::HashSet<u32> {
    const LOCKERS: &[&str] = &["hyprlock", "swaylock", "gtklock", "waylock"];
    let Ok(dir) = fs::read_dir("/proc") else { return Default::default() };
    dir.flatten()
        .filter(|e| e.file_name().to_string_lossy().bytes().all(|b| b.is_ascii_digit()))
        .filter(|e| read(&e.path().join("comm").to_string_lossy()).is_some_and(|c| LOCKERS.contains(&c.trim())))
        .filter_map(|e| {
            use std::os::unix::fs::MetadataExt;
            fs::metadata(e.path()).ok().map(|m| m.uid())
        })
        .collect()
}

fn atime_of(dev: &str) -> Option<u64> {
    use std::os::unix::fs::MetadataExt;
    let m = fs::metadata(format!("/dev/{dev}")).ok()?;
    Some(m.atime().max(m.mtime()) as u64)
}

// ---- D-Bus ---------------------------------------------------------------------------------

type Props = HashMap<String, OwnedValue>;

fn prop<T>(p: &Props, key: &str) -> Option<T>
where
    T: TryFrom<OwnedValue>,
{
    T::try_from(p.get(key)?.try_clone().ok()?).ok()
}

async fn get_all(c: &Connection, dest: &str, path: &str, iface: &str) -> Option<Props> {
    let reply =
        c.call_method(Some(dest), path, Some("org.freedesktop.DBus.Properties"), "GetAll", &(iface,)).await.ok()?;
    reply.body().deserialize::<Props>().ok()
}

async fn sessions(c: &Connection, now: u64) -> Vec<Session> {
    let Ok(reply) = c
        .call_method(
            Some("org.freedesktop.login1"),
            "/org/freedesktop/login1",
            Some("org.freedesktop.login1.Manager"),
            "ListSessions",
            &(),
        )
        .await
    else {
        return vec![];
    };
    let list: Vec<(String, u32, String, String, OwnedObjectPath)> = reply.body().deserialize().unwrap_or_default();
    let locked = locked_uids();
    let mut out = vec![];
    for (_, uid, user, _, path) in list {
        let Some(p) = get_all(c, "org.freedesktop.login1", path.as_str(), "org.freedesktop.login1.Session").await
        else {
            continue;
        };
        if prop::<String>(&p, "State").as_deref() == Some("closing") {
            continue;
        }
        let tty: String = prop(&p, "TTY").unwrap_or_default();
        let started = prop::<u64>(&p, "Timestamp").unwrap_or(0) / 1_000_000;
        let idle_since = prop::<u64>(&p, "IdleSinceHint").unwrap_or(0) / 1_000_000;
        let idle = prop::<bool>(&p, "IdleHint").unwrap_or(false);
        let kind = session_kind(
            &prop::<String>(&p, "Service").unwrap_or_default(),
            &tty,
            prop(&p, "Remote").unwrap_or(false),
            &prop::<String>(&p, "Type").unwrap_or_default(),
        );
        // Typing on a terminal touches its device: the most precise "last action". A desktop
        // gets its input from evdev, not the tty: logind's idle hint is the source there.
        let last_active = if !tty.is_empty() && kind != "desktop" {
            atime_of(&tty).unwrap_or(started)
        } else if idle {
            idle_since.max(started)
        } else {
            now
        };
        out.push(Session {
            user,
            uid,
            locked: kind == "desktop" && locked.contains(&uid),
            class: prop(&p, "Class").unwrap_or_default(),
            kind,
            started,
            last_active,
        });
    }
    out
}

/// The primary link from NetworkManager: the first activated Wi-Fi device, else wired.
/// The default route's interface with the lowest metric (/proc/net/route).
fn default_route_iface() -> Option<String> {
    let s = std::fs::read_to_string("/proc/net/route").ok()?;
    s.lines()
        .skip(1)
        .filter_map(|l| {
            let f: Vec<&str> = l.split_whitespace().collect();
            (f.len() > 6 && f[1] == "00000000").then(|| (f[6].parse::<u32>().unwrap_or(u32::MAX), f[0].to_string()))
        })
        .min()
        .map(|(_, d)| d)
}

/// A GPU's devfreq clock (cur/max, %), for GPUs without a busy counter.
fn gpu_clock_pct() -> Option<f32> {
    let d = std::fs::read_dir("/sys/class/devfreq").ok()?.flatten().find(|e| e.file_name().to_string_lossy().ends_with(".gpu"))?.path();
    let cur: f64 = std::fs::read_to_string(d.join("cur_freq")).ok()?.trim().parse().ok()?;
    let max: f64 = std::fs::read_to_string(d.join("max_freq")).ok()?.trim().parse().ok()?;
    (max > 0.0).then(|| (cur * 100.0 / max).min(100.0) as f32)
}

async fn network(c: &Connection) -> Option<(Net, String)> {
    const NM: &str = "org.freedesktop.NetworkManager";
    let reply = c.call_method(Some(NM), "/org/freedesktop/NetworkManager", Some(NM), "GetDevices", &()).await.ok()?;
    let devices: Vec<OwnedObjectPath> = reply.body().deserialize().ok()?;
    let mut wired = None;
    for d in devices {
        let Some(p) = get_all(c, NM, d.as_str(), "org.freedesktop.NetworkManager.Device").await else { continue };
        if prop::<u32>(&p, "State") != Some(100) {
            continue; // not activated
        }
        let iface: String = prop(&p, "Interface").unwrap_or_default();
        let ip = ipv4_of(&iface);
        match prop::<u32>(&p, "DeviceType") {
            Some(2) => {
                // let w = get_all(c, NM, d.as_str(), "org.freedesktop.NetworkManager.Device.Wireless").await?;
                // let ap: OwnedObjectPath = prop(&w, "ActiveAccessPoint")?;
                // Our own hotspot (Mode 3, AP) isn't the uplink (round 13b: the Fairphone showed its
                // hotspot, signal 0, and no traffic); nor is a Wi-Fi device without an access point.
                let Some(w) = get_all(c, NM, d.as_str(), "org.freedesktop.NetworkManager.Device.Wireless").await else { continue };
                if prop::<u32>(&w, "Mode") == Some(3) {
                    continue;
                }
                let Some(ap) = prop::<OwnedObjectPath>(&w, "ActiveAccessPoint").filter(|a| a.as_str() != "/") else { continue };
                let a = get_all(c, NM, ap.as_str(), "org.freedesktop.NetworkManager.AccessPoint").await;
                let a = a.unwrap_or_default();
                let ssid: Vec<u8> = prop(&a, "Ssid").unwrap_or_default();
                let net = Net {
                    kind: LinkKind::Wifi,
                    name: String::from_utf8_lossy(&ssid).into_owned(),
                    signal_pct: prop(&a, "Strength"),
                    freq_mhz: prop(&a, "Frequency"),
                    bitrate_mbps: prop::<u32>(&w, "Bitrate").map(|k| k / 1000),
                    ip,
                    ..Default::default()
                };
                return Some((net, iface));
            }
            Some(1) if wired.is_none() => {
                // The connection's name ("Wired connection 1", or what you called it).
                let mut name = "Wired".to_string();
                if let Some(active) = prop::<OwnedObjectPath>(&p, "ActiveConnection") {
                    let a = get_all(c, NM, active.as_str(), "org.freedesktop.NetworkManager.Connection.Active").await;
                    if let Some(id) = a.and_then(|a| prop::<String>(&a, "Id")) {
                        name = id;
                    }
                }
                wired = Some((Net { kind: LinkKind::Wired, name, ip, ..Default::default() }, iface));
            }
            _ => {}
        }
    }
    wired
}

async fn bluetooth(c: &Connection) -> Bluetooth {
    type Objects = HashMap<OwnedObjectPath, HashMap<String, Props>>;
    let Ok(reply) = c
        .call_method(Some("org.bluez"), "/", Some("org.freedesktop.DBus.ObjectManager"), "GetManagedObjects", &())
        .await
    else {
        return Bluetooth::default();
    };
    let objects: Objects = reply.body().deserialize().unwrap_or_default();
    let mut bt = Bluetooth::default();
    let mut paths: Vec<&OwnedObjectPath> = objects.keys().collect();
    paths.sort_by(|a, b| a.as_str().cmp(b.as_str()));
    for path in paths {
        let ifaces = &objects[path];
        if let Some(a) = ifaces.get("org.bluez.Adapter1") {
            if !bt.present {
                bt.present = true;
                bt.powered = prop(a, "Powered").unwrap_or(false);
                bt.discoverable = prop(a, "Discoverable").unwrap_or(false);
                bt.alias = prop(a, "Alias").unwrap_or_default();
            }
        }
        if let Some(d) = ifaces.get("org.bluez.Device1") {
            if prop(d, "Paired").unwrap_or(false) {
                bt.paired += 1;
            }
            if prop(d, "Connected").unwrap_or(false) {
                bt.connected.push(BtDevice {
                    name: prop(d, "Alias").or_else(|| prop(d, "Name")).unwrap_or_else(|| "device".into()),
                    battery_pct: ifaces.get("org.bluez.Battery1").and_then(|b| prop(b, "Percentage")),
                });
            }
        }
    }
    bt
}

// ---- sampler -------------------------------------------------------------------------------

const HISTORY: usize = 48;

fn push(h: &mut Vec<f64>, v: f64) {
    if h.len() == HISTORY {
        h.remove(0);
    }
    h.push(v);
}

/// Throughput samples as 0..=100 of their recent peak; `floor` (bytes/s) keeps a quiet link
/// near zero instead of blowing tiny noise up to full height.
pub fn scaled(v: &[f64], floor: f64) -> Vec<f32> {
    let peak = v.iter().copied().fold(floor, f64::max);
    v.iter().map(|x| (x / peak * 100.0).clamp(0.0, 100.0) as f32).collect()
}

/// Raw samples for the charts (see model::Charts).
#[derive(Default)]
struct Histories {
    cpu: Vec<f64>,
    gpu: Vec<f64>,
    mem: Vec<f64>,
    disk: Vec<f64>,
    disk_read: Vec<f64>,
    disk_write: Vec<f64>,
    net_rx: Vec<f64>,
    net_tx: Vec<f64>,
    battery: Vec<f64>,
}

impl Histories {
    fn charts(&self) -> Charts {
        let pct = |v: &[f64]| v.iter().map(|x| x.clamp(0.0, 100.0) as f32).collect();
        // Shared scale for download and upload, so their heights compare.
        let io_peak = self.disk_read.iter().chain(&self.disk_write).copied().fold(1_000_000.0, f64::max);
        let link_peak = self.net_rx.iter().chain(&self.net_tx).copied().fold(50_000.0, f64::max);
        Charts {
            cpu: pct(&self.cpu),
            gpu: pct(&self.gpu),
            mem: pct(&self.mem),
            disk: pct(&self.disk),
            // Read and write share a scale (at least 1 MB/s) so their heights compare.
            disk_read: scaled(&self.disk_read, io_peak),
            disk_write: scaled(&self.disk_write, io_peak),
            net_rx: scaled(&self.net_rx, link_peak),
            net_tx: scaled(&self.net_tx, link_peak),
            battery: pct(&self.battery),
        }
    }
}

/// Keeps the previous counters, so each `sample` can turn them into rates.
pub struct Sampler {
    name: String,
    bus: Option<Connection>,
    root_disk: Option<String>,
    gpu_stats: Option<String>,
    volt_alarm: Option<String>,
    last: Option<Instant>,
    cpu: Option<(u64, u64)>,
    disk: Option<(u64, u64)>,
    gpu: Option<(u64, u64)>,
    net: Option<(String, u64, u64)>,
    history: Histories,
    slow: Option<(Instant, Net, String, Bluetooth, Vec<Session>)>,
    links: crate::links::Tracker,
    remote: Option<(Instant, Vec<Link>)>,
}

impl Sampler {
    pub async fn new(name: String) -> Sampler {
        let root_disk = read("/proc/self/mountinfo").and_then(|m| parse_root_source(&m)).map(|s| disk_of(&s));
        let gpu_stats = fs::read_dir("/sys/class/drm")
            .ok()
            .and_then(|d| d.flatten().map(|e| e.path().join("device/gpu_stats")).find(|p| p.exists()));
        let volt_alarm = fs::read_dir("/sys/class/hwmon").ok().and_then(|d| {
            d.flatten()
                .map(|e| e.path())
                .find(|p| read(&p.join("name").to_string_lossy()).as_deref().map(str::trim) == Some("rpi_volt"))
                .map(|p| p.join("in0_lcrit_alarm"))
        });
        Sampler {
            name,
            bus: Connection::system().await.ok(),
            root_disk,
            gpu_stats: gpu_stats.map(|p| p.to_string_lossy().into_owned()),
            volt_alarm: volt_alarm.map(|p| p.to_string_lossy().into_owned()),
            last: None,
            cpu: None,
            disk: None,
            gpu: None,
            net: None,
            history: Histories::default(),
            slow: None,
            links: crate::links::Tracker::new(),
            remote: None,
        }
    }

    pub async fn sample(&mut self) -> Snapshot {
        let now_i = Instant::now();
        let dt = self.last.map(|l| now_i.duration_since(l).as_secs_f64()).unwrap_or(0.0);
        self.last = Some(now_i);
        let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0);
        let rate = |prev: Option<u64>, cur: u64| match (prev, dt > 0.0) {
            (Some(p), true) => cur.saturating_sub(p) as f64 / dt,
            _ => 0.0,
        };

        // CPU
        let times = read("/proc/stat").and_then(|s| parse_cpu_times(&s));
        let usage = match (self.cpu, times) {
            (Some((b0, t0)), Some((b1, t1))) if t1 > t0 => (b1 - b0) as f32 * 100.0 / (t1 - t0) as f32,
            _ => 0.0,
        };
        self.cpu = times.or(self.cpu);
        push(&mut self.history.cpu, usage as f64);
        let cpu = Cpu {
            usage_pct: usage,
            load1: read("/proc/loadavg")
                .and_then(|s| s.split_whitespace().next().and_then(|x| x.parse().ok()))
                .unwrap_or(0.0),
            temp_c: read_num::<f32>("/sys/class/thermal/thermal_zone0/temp").map(|m| m / 1000.0),
            freq_mhz: read_num::<u32>("/sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq").map(|k| k / 1000),
            undervoltage: self.volt_alarm.as_deref().and_then(read_num::<u8>) == Some(1),
        };

        // GPU (v3d busy time across its queues) + connected outputs
        let g = self.gpu_stats.as_deref().and_then(read).and_then(|s| parse_gpu_stats(&s));
        let busy_pct = match (self.gpu, g) {
            (Some((t0, b0)), Some((t1, b1))) if t1 > t0 => {
                Some(((b1.saturating_sub(b0)) as f64 * 100.0 / (t1 - t0) as f64).min(100.0) as f32)
            }
            (_, Some(_)) => Some(0.0),
            _ => None,
        };
        self.gpu = g.or(self.gpu);
        // No busy counter (the Fairphone's Adreno: msm has none in sysfs): its clock as a share of
        // the maximum (devfreq's simple_ondemand raises it with the load). Round 13b.
        let busy_pct = busy_pct.or_else(gpu_clock_pct);
        let gpu = Gpu { busy_pct, outputs: connected_outputs() };

        // Disk
        let io = self.root_disk.as_deref().and_then(|d| read("/proc/diskstats").and_then(|s| parse_diskstats(&s, d)));
        let disk = Disk {
            space: statvfs("/").unwrap_or_default(),
            read_bps: io.map(|(r, _)| rate(self.disk.map(|d| d.0), r) * 512.0).unwrap_or(0.0),
            write_bps: io.map(|(_, w)| rate(self.disk.map(|d| d.1), w) * 512.0).unwrap_or(0.0),
        };
        self.disk = io.or(self.disk);

        // D-Bus data changes slowly: every 3 s.
        let stale = self.slow.as_ref().map(|s| now_i.duration_since(s.0).as_secs() >= 3).unwrap_or(true);
        if stale {
            let (net, iface) = match &self.bus {
                Some(c) => network(c).await.unwrap_or_default(),
                None => Default::default(),
            };
            let bt = match &self.bus {
                Some(c) => bluetooth(c).await,
                None => Bluetooth::default(),
            };
            let ss = match &self.bus {
                Some(c) => sessions(c, now).await,
                None => vec![],
            };
            self.slow = Some((now_i, net, iface, bt, ss));
        }
        let (_, net0, iface, bt, ss) = self.slow.clone().expect("filled above");
        // Remote links: every 2 s (rates are per interval, so an even cadence).
        if self.remote.as_ref().map(|r| now_i.duration_since(r.0).as_secs() >= 2).unwrap_or(true) {
            self.remote = Some((now_i, self.links.sample().await));
        }
        let links = self.remote.as_ref().map(|r| r.1.clone()).unwrap_or_default();

        // Network throughput on the primary link
        let mut net = net0;
        // No NetworkManager link (the Fairphone on the Pi's internet over USB, unmanaged usb0): the
        // default route's interface, so the speeds still show (round 13b).
        let iface = if iface.is_empty() {
            match default_route_iface() {
                Some(d) => {
                    // (Wi-Fi when it is one: the Pi's web dashboard drew "WIRED wlan0" before
                    // NetworkManager had the link up, round 14. Was: LinkKind::Wired always.)
                    let wifi = std::path::Path::new(&format!("/sys/class/net/{d}/wireless")).exists();
                    net.kind = if wifi { LinkKind::Wifi } else { LinkKind::Wired };
                    net.name = format!("{d} (default route)");
                    net.ip = ipv4_of(&d);
                    d
                }
                None => iface,
            }
        } else {
            iface
        };
        if !iface.is_empty() {
            let rx: u64 = read_num(&format!("/sys/class/net/{iface}/statistics/rx_bytes")).unwrap_or(0);
            let tx: u64 = read_num(&format!("/sys/class/net/{iface}/statistics/tx_bytes")).unwrap_or(0);
            if let Some((prev_if, prx, ptx)) = &self.net {
                if *prev_if == iface {
                    net.rx_bps = rate(Some(*prx), rx);
                    net.tx_bps = rate(Some(*ptx), tx);
                }
            }
            self.net = Some((iface, rx, tx));
        }
        net.tailscale_ip = ipv4_of("tailscale0");
        let env_or = |k: &str, d: &str| std::env::var(k).unwrap_or_else(|_| d.to_string());
        let hot_ip = env_or("SOS_DASHBOARD_HOTSPOT", "10.42.4.1/24");
        let hot_ip = hot_ip.split('/').next().unwrap_or_default().to_string();
        net.hotspot = read(&env_or("SOS_DASHBOARD_NETD", "/run/sos-netd/state"))
            .and_then(|s| hotspot_line(&s, &self.name, &hot_ip));
        let pairing = read(&env_or("SOS_DASHBOARD_BT_PENDING", "/run/bt-access/pending"))
            .and_then(|s| parse_pending(&s, now));
        let mem = read("/proc/meminfo").and_then(|s| parse_meminfo(&s)).unwrap_or_default();
        push(&mut self.history.gpu, gpu.busy_pct.unwrap_or(0.0) as f64);
        push(&mut self.history.mem, fmt::pct(mem.used, mem.total) as f64);
        push(&mut self.history.disk, fmt::pct(disk.space.used, disk.space.total) as f64);
        push(&mut self.history.disk_read, disk.read_bps);
        push(&mut self.history.disk_write, disk.write_bps);
        push(&mut self.history.net_rx, net.rx_bps);
        push(&mut self.history.net_tx, net.tx_bps);
        let battery = battery();
        if let Some(b) = &battery {
            push(&mut self.history.battery, b.percent as f64);
        }

        Snapshot {
            name: self.name.clone(),
            now_unix: now,
            clock: local_clock(now),
            uptime_s: read("/proc/uptime").map(|s| parse_uptime(&s)).unwrap_or(0),
            cpu,
            mem,
            battery,
            power_ok: self.volt_alarm.as_deref().and_then(read_num::<u8>).map(|a| a == 0),
            charts: self.history.charts(),
            gpu,
            disk,
            net,
            bt,
            links,
            pairing,
            users: fold_users(&ss)
                .into_iter()
                .map(|u| User { last_command: last_command(LAST_COMMAND_DIR, &u.name, u.uid), ..u })
                .collect(),
        }
    }
}

/// DRM connectors that have a display attached, e.g. ["HDMI-A-1"].
fn connected_outputs() -> Vec<String> {
    let Ok(dir) = fs::read_dir("/sys/class/drm") else { return vec![] };
    let mut out: Vec<String> = dir
        .flatten()
        .filter(|e| read(&e.path().join("status").to_string_lossy()).as_deref().map(str::trim) == Some("connected"))
        .filter_map(|e| {
            let n = e.file_name().to_string_lossy().into_owned();
            n.split_once('-').map(|(_, conn)| conn.to_string())
        })
        .collect();
    out.sort();
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cpu_times_count_iowait_as_idle() {
        let stat = "cpu  100 0 50 800 50 0 0 0 0 0\ncpu0 1 2 3 4\n";
        assert_eq!(parse_cpu_times(stat), Some((150, 1000)));
        assert_eq!(parse_cpu_times("intr 1 2"), None);
    }

    #[test]
    fn meminfo_uses_available() {
        let m = "MemTotal:        8000000 kB\nMemFree:  100 kB\nMemAvailable:    6000000 kB\n";
        let u = parse_meminfo(m).unwrap();
        assert_eq!((u.used, u.total), (2_000_000 * 1024, 8_000_000 * 1024));
    }

    #[test]
    fn diskstats_and_root_device() {
        let ds = " 179       0 mmcblk0 1 2 300 4 5 6 700 8 9 10 11\n 179       2 mmcblk0p2 1 2 30 4 5 6 70 8\n";
        assert_eq!(parse_diskstats(ds, "mmcblk0"), Some((300, 700)));
        assert_eq!(parse_diskstats(ds, "sda"), None);
        let mi = "22 1 179:2 / / rw,noatime shared:1 - btrfs /dev/mmcblk0p2 rw\n\
                  30 22 179:1 / /boot rw - vfat /dev/mmcblk0p1 rw\n";
        assert_eq!(parse_root_source(mi).as_deref(), Some("/dev/mmcblk0p2"));
        assert_eq!(disk_of("/dev/mmcblk0p2"), "mmcblk0");
        assert_eq!(disk_of("/dev/nvme0n1p3"), "nvme0n1");
        assert_eq!(disk_of("/dev/sda2"), "sda");
        assert_eq!(disk_of("/dev/vda"), "vda");
    }

    #[test]
    fn gpu_stats_sum_all_queues() {
        let s = "queue\ttimestamp\tjobs\truntime\nbin\t1000\t7\t30\nrender\t1000\t7\t200\ntfu\t1000\t0\t0\n";
        assert_eq!(parse_gpu_stats(s), Some((1000, 230)));
        assert_eq!(parse_gpu_stats("queue\ttimestamp\tjobs\truntime\n"), None);
        assert_eq!(parse_uptime("1234.56 99.0\n"), 1234);
    }

    #[test]
    fn commands_are_cleaned_and_must_belong_to_the_user() {
        assert_eq!(clean_command("  git   push\torigin main \n second line").as_deref(), Some("git push origin main"));
        assert_eq!(clean_command("\n\n  ls -la\n").as_deref(), Some("ls -la"));
        assert_eq!(clean_command("   \n"), None);
        assert_eq!(clean_command(&"x".repeat(500)).map(|s| s.len()), Some(160));

        use std::os::unix::fs::MetadataExt;
        let dir = std::env::temp_dir().join(format!("sos-dashboard-test-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join("me"), "cargo test\n").unwrap();
        let me = fs::metadata(dir.join("me")).unwrap().uid();
        let d = dir.to_str().unwrap();
        assert_eq!(last_command(d, "me", me).as_deref(), Some("cargo test"));
        assert_eq!(last_command(d, "me", me + 1), None, "someone else's file");
        assert_eq!(last_command(d, "../me", me), None);
        assert_eq!(last_command(d, "nobody", me), None);
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn batteries_from_uevent() {
        let laptop = parse_uevent(
            "POWER_SUPPLY_NAME=BAT0\nPOWER_SUPPLY_TYPE=Battery\nPOWER_SUPPLY_STATUS=Discharging\n\
             POWER_SUPPLY_PRESENT=1\nPOWER_SUPPLY_ENERGY_FULL_DESIGN=60000000\nPOWER_SUPPLY_ENERGY_FULL=54000000\n\
             POWER_SUPPLY_ENERGY_NOW=27000000\nPOWER_SUPPLY_POWER_NOW=9000000\nPOWER_SUPPLY_CAPACITY=50\n",
        );
        let b = parse_battery(&laptop).unwrap();
        assert_eq!((b.percent, b.state), (50.0, Charge::Discharging));
        assert_eq!(b.time_left_s, Some(3 * 3600)); // 27 Wh at 9 W
        assert_eq!(b.power_w, Some(9.0));
        assert_eq!(b.health_pct, Some(90.0));

        // A phone-style battery: charge + current counters, charging.
        let phone = parse_uevent(
            "POWER_SUPPLY_TYPE=Battery\nPOWER_SUPPLY_STATUS=Charging\nPOWER_SUPPLY_CHARGE_NOW=2000000\n\
             POWER_SUPPLY_CHARGE_FULL=4000000\nPOWER_SUPPLY_CURRENT_NOW=-1000000\nPOWER_SUPPLY_VOLTAGE_NOW=4000000\n",
        );
        let b = parse_battery(&phone).unwrap();
        assert_eq!((b.percent, b.state, b.time_left_s), (50.0, Charge::Charging, Some(2 * 3600)));
        assert_eq!(b.power_w, Some(4.0));

        // A Bluetooth mouse's battery and a charger are not the machine's battery.
        let mouse = parse_uevent("POWER_SUPPLY_TYPE=Battery\nPOWER_SUPPLY_SCOPE=Device\nPOWER_SUPPLY_CAPACITY=80\n");
        assert_eq!(parse_battery(&mouse), None);
        assert_eq!(parse_battery(&parse_uevent("POWER_SUPPLY_TYPE=Mains\nPOWER_SUPPLY_ONLINE=1\n")), None);
    }

    #[test]
    fn throughput_charts_scale_to_their_peak_with_a_floor() {
        assert_eq!(scaled(&[0.0, 50.0, 100.0], 10.0), vec![0.0, 50.0, 100.0]);
        // Quiet link: 2 kB/s against a 50 kB/s floor stays low, not full height.
        assert_eq!(scaled(&[2_000.0], 50_000.0), vec![4.0]);
        assert!(scaled(&[], 1.0).is_empty());
    }

    #[test]
    fn pairing_requests_until_their_deadline() {
        let p = parse_pending("123456\tPixel 8\t1000\n", 990).unwrap();
        assert_eq!((p.name.as_str(), p.code.as_str(), p.secs_left), ("Pixel 8", "123456", 10));
        assert_eq!(parse_pending("123456\tPixel 8\t1000\n", 1000), None); // expired
        assert_eq!(parse_pending("\tOld keyboard\t1000", 1).map(|p| p.code), Some(String::new()));
        assert_eq!(parse_pending("garbage", 1), None);
    }

    #[test]
    fn hotspot_lines_from_pi4_netd() {
        let l = |s| hotspot_line(s, "izels-pi4", "10.42.4.1");
        assert_eq!(l("share 36 alongside the Wi-Fi").as_deref(), Some("hotspot izels-pi4 · 10.42.4.1 · ch 36, sharing"));
        assert!(l("fallback - no network: own hotspot (0 devices)").unwrap().contains("no other network"));
        assert!(l("radio - whole radio, sharing Ethernet").unwrap().contains("Ethernet"));
        assert_eq!(l("off 2.4GHz uplink on 2.4 GHz"), None);
        assert_eq!(l(""), None);
    }

    #[test]
    fn session_kinds() {
        assert_eq!(session_kind("sshd", "pts/0", true, "tty"), "ssh");
        assert_eq!(session_kind("login", "tty1", false, "wayland"), "desktop");
        assert_eq!(session_kind("login", "tty1", false, "tty"), "desktop");
        assert_eq!(session_kind("login", "pts/3", false, "tty"), "bt");
        assert_eq!(session_kind("login", "ttyS1", false, "tty"), "serial");
        assert_eq!(session_kind("login", "tty2", false, "tty"), "console");
    }

    #[test]
    fn users_fold_sessions_and_skip_the_service_manager() {
        let s = |user: &str, class: &str, kind: &str, started, last| Session {
            user: user.into(),
            uid: 1000,
            locked: kind == "desktop",
            class: class.into(),
            kind: kind.into(),
            started,
            last_active: last,
        };
        let users = fold_users(&[
            s("izel", "user", "desktop", 100, 500),
            s("izel", "user", "ssh", 50, 900),
            s("izel", "manager", "other", 10, 10),
            s("izel", "user", "ssh", 300, 400),
            s("guest", "user", "ssh", 700, 950),
        ]);
        assert_eq!(users.len(), 2);
        assert_eq!(users[0].name, "guest"); // most recently active first
        let izel = &users[1];
        assert_eq!((izel.sessions, izel.first_login, izel.last_active), (3, 50, 900));
        assert_eq!(izel.kinds, vec!["desktop", "ssh"]);
        assert!(izel.locked && !users[0].locked);
    }
}
