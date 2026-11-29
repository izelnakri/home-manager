//! Remote links: which devices use this machine over the network right now, by which route
//! (its own hotspot, the local network, Tailscale direct or via a relay), how far away
//! (round trip) and how much it sends them. The dashboard's "is my stream on a good path?".
//!
//! Sources, all readable without privileges:
//! - Tailscale's local API (/run/tailscale/tailscaled.sock): peers, their current path, bytes;
//!   a disco ping per active peer every 10 s gives the latency and confirms the path.
//! - sock_diag netlink (what `ss -ti` uses): established TCP connections to services listening
//!   here (ssh, Moonlight's setup ports, VNC via an SSH tunnel, dev servers) with the kernel's
//!   smoothed round-trip time; names the app and covers clients that don't use Tailscale.
//! - /proc/net/arp + NetworkManager's DHCP leases: devices on this machine's own hotspot.
//!
//! Parsers are pure (tested below); everything returns empty when a source is missing.

use std::collections::{BTreeMap, HashMap};
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use crate::model::{Link, Route};

// ---- addresses ------------------------------------------------------------------------------

/// Tailscale's own addresses (CGNAT 100.64/10, fd7a:115c:a1e0::/48): a peer, not a route.
pub fn is_tailscale(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v) => v.octets()[0] == 100 && (v.octets()[1] & 0xc0) == 64,
        IpAddr::V6(v) => v.segments()[..3] == [0xfd7a, 0x115c, 0xa1e0],
    }
}

/// A local-network address (no internet hop in between).
pub fn is_local(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v) => v.is_private() || v.is_link_local(),
        IpAddr::V6(v) => (v.segments()[0] & 0xfe00) == 0xfc00 || (v.segments()[0] & 0xffc0) == 0xfe80,
    }
}

/// "10.42.4.1/24" -> (10.42.4.1, mask)
pub fn parse_net(s: &str) -> Option<(Ipv4Addr, u32)> {
    let (ip, len) = s.trim().split_once('/')?;
    let len: u32 = len.parse().ok().filter(|l| *l <= 32)?;
    Some((ip.parse().ok()?, if len == 0 { 0 } else { u32::MAX << (32 - len) }))
}

fn in_net(ip: IpAddr, net: Option<(Ipv4Addr, u32)>) -> bool {
    match (ip, net) {
        (IpAddr::V4(v), Some((n, mask))) => u32::from(v) & mask == u32::from(n) & mask,
        _ => false,
    }
}

/// Where a peer's packets go, from the address they come from/go to.
pub fn route_of(endpoint: IpAddr, hotspot: Option<(Ipv4Addr, u32)>) -> Route {
    if in_net(endpoint, hotspot) {
        Route::Hotspot
    } else if is_local(endpoint) {
        Route::Lan
    } else {
        Route::Direct
    }
}

/// "192.168.1.5:41641" / "[fe80::1]:41641" -> the IP.
fn endpoint_ip(s: &str) -> Option<IpAddr> {
    s.parse::<std::net::SocketAddr>().ok().map(|a| a.ip())
}

/// What runs on a local port, for the row's app list.
pub fn app_of(port: u16) -> String {
    match port {
        22 => "ssh".into(),
        5900 => "vnc".into(),
        47984 | 47989 | 48010 => "moonlight".into(),
        47990 => "sunshine".into(),
        p => format!(":{p}"),
    }
}

// ---- TCP connections (sock_diag) ------------------------------------------------------------

#[derive(Clone, Debug, PartialEq)]
pub struct Sock {
    pub listen: bool,
    pub local: IpAddr,
    pub local_port: u16,
    pub remote: IpAddr,
    pub remote_port: u16,
    /// Smoothed round-trip time (µs), from the kernel's tcp_info.
    pub rtt_us: Option<u32>,
}

const SOCK_DIAG_BY_FAMILY: u16 = 20;
const NLMSG_ERROR: u16 = 2;
const NLMSG_DONE: u16 = 3;
const INET_DIAG_INFO: u16 = 2;
const TCP_ESTABLISHED: u8 = 1;
const TCP_LISTEN: u8 = 10;
const TCPI_RTT: usize = 68; // offset of tcpi_rtt in struct tcp_info

fn u16_ne(b: &[u8], at: usize) -> u16 {
    u16::from_ne_bytes([b[at], b[at + 1]])
}
fn u32_ne(b: &[u8], at: usize) -> u32 {
    u32::from_ne_bytes(b[at..at + 4].try_into().unwrap())
}

fn addr(family: u8, raw: &[u8]) -> IpAddr {
    if family == libc::AF_INET as u8 {
        IpAddr::V4(Ipv4Addr::new(raw[0], raw[1], raw[2], raw[3]))
    } else {
        let v6 = Ipv6Addr::from(<[u8; 16]>::try_from(&raw[..16]).unwrap());
        v6.to_ipv4_mapped().map(IpAddr::V4).unwrap_or(IpAddr::V6(v6))
    }
}

/// One recv() worth of sock_diag replies. Returns false once the dump is complete.
pub fn parse_diag(mut b: &[u8], out: &mut Vec<Sock>) -> bool {
    while b.len() >= 16 {
        let len = u32_ne(b, 0) as usize;
        let typ = u16_ne(b, 4);
        if len < 16 || len > b.len() {
            return false;
        }
        if typ == NLMSG_DONE || typ == NLMSG_ERROR {
            return false;
        }
        let m = &b[16..len];
        if typ == SOCK_DIAG_BY_FAMILY && m.len() >= 72 {
            let (family, state) = (m[0], m[1]);
            let mut rtt_us = None;
            let mut a = &m[72..];
            while a.len() >= 4 {
                let alen = u16_ne(a, 0) as usize;
                if alen < 4 || alen > a.len() {
                    break;
                }
                if u16_ne(a, 2) == INET_DIAG_INFO && alen >= 4 + TCPI_RTT + 4 {
                    rtt_us = Some(u32_ne(a, 4 + TCPI_RTT));
                }
                a = &a[((alen + 3) & !3).min(a.len())..];
            }
            out.push(Sock {
                listen: state == TCP_LISTEN,
                local_port: u16::from_be_bytes([m[4], m[5]]),
                remote_port: u16::from_be_bytes([m[6], m[7]]),
                local: addr(family, &m[8..24]),
                remote: addr(family, &m[24..40]),
                rtt_us,
            });
        }
        b = &b[((len + 3) & !3).min(b.len())..];
    }
    true
}

/// Listening and established TCP sockets (IPv4 + IPv6), like `ss -tli state ...`.
pub fn tcp_sockets() -> Vec<Sock> {
    let mut out = vec![];
    for family in [libc::AF_INET as u8, libc::AF_INET6 as u8] {
        let _ = dump(family, &mut out);
    }
    out
}

fn dump(family: u8, out: &mut Vec<Sock>) -> Option<()> {
    // SAFETY: plain socket syscalls on a buffer we own; the fd is closed on every path.
    unsafe {
        let fd = libc::socket(libc::AF_NETLINK, libc::SOCK_DGRAM | libc::SOCK_CLOEXEC, libc::NETLINK_SOCK_DIAG);
        if fd < 0 {
            return None;
        }
        let tv = libc::timeval { tv_sec: 1, tv_usec: 0 };
        libc::setsockopt(
            fd,
            libc::SOL_SOCKET,
            libc::SO_RCVTIMEO,
            &tv as *const _ as *const libc::c_void,
            std::mem::size_of::<libc::timeval>() as u32,
        );
        let mut req = [0u8; 72];
        req[0..4].copy_from_slice(&72u32.to_ne_bytes());
        req[4..6].copy_from_slice(&SOCK_DIAG_BY_FAMILY.to_ne_bytes());
        req[6..8].copy_from_slice(&((libc::NLM_F_REQUEST | libc::NLM_F_DUMP) as u16).to_ne_bytes());
        req[16] = family;
        req[17] = libc::IPPROTO_TCP as u8;
        req[18] = 1 << (INET_DIAG_INFO - 1); // ask for tcp_info
        let states: u32 = (1 << TCP_ESTABLISHED) | (1 << TCP_LISTEN);
        req[20..24].copy_from_slice(&states.to_ne_bytes());
        let mut ok = libc::send(fd, req.as_ptr() as *const libc::c_void, req.len(), 0) == req.len() as isize;
        let mut buf = vec![0u8; 32 * 1024];
        while ok {
            let n = libc::recv(fd, buf.as_mut_ptr() as *mut libc::c_void, buf.len(), 0);
            ok = n > 0 && parse_diag(&buf[..n as usize], out);
        }
        libc::close(fd);
    }
    Some(())
}

/// Connections made *to* this machine: established sockets on a port something listens on.
pub fn inbound(socks: &[Sock]) -> Vec<&Sock> {
    let listening: std::collections::HashSet<u16> = socks.iter().filter(|s| s.listen).map(|s| s.local_port).collect();
    socks.iter().filter(|s| !s.listen && listening.contains(&s.local_port)).collect()
}

// ---- Tailscale local API ---------------------------------------------------------------------

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Peer {
    pub name: String,
    pub ips: Vec<IpAddr>,
    pub active: bool,
    pub online: bool,
    /// Direct UDP endpoint in use ("" = none).
    pub cur_addr: String,
    /// DERP relay region code ("mad"), used when there's no direct path.
    pub relay: String,
    pub peer_relay: String,
    pub rx: u64,
    pub tx: u64,
}

fn s(v: &serde_json::Value, k: &str) -> String {
    v.get(k).and_then(|x| x.as_str()).unwrap_or("").to_string()
}

/// /localapi/v0/status -> the other devices on the tailnet.
pub fn parse_status(json: &str) -> Vec<Peer> {
    let Ok(v) = serde_json::from_str::<serde_json::Value>(json) else { return vec![] };
    let Some(peers) = v.get("Peer").and_then(|p| p.as_object()) else { return vec![] };
    let mut out: Vec<Peer> = peers
        .values()
        .map(|p| {
            // The MagicDNS name ("quest-3") over the OS hostname (Android reports "localhost").
            let dns = s(p, "DNSName");
            let label = dns.split('.').next().unwrap_or("").to_string();
            Peer {
                name: if label.is_empty() { s(p, "HostName") } else { label },
                ips: p
                    .get("TailscaleIPs")
                    .and_then(|x| x.as_array())
                    .map(|a| a.iter().filter_map(|x| x.as_str()?.parse().ok()).collect())
                    .unwrap_or_default(),
                active: p.get("Active").and_then(|x| x.as_bool()).unwrap_or(false),
                online: p.get("Online").and_then(|x| x.as_bool()).unwrap_or(false),
                cur_addr: s(p, "CurAddr"),
                relay: s(p, "Relay"),
                peer_relay: s(p, "PeerRelay"),
                rx: p.get("RxBytes").and_then(|x| x.as_u64()).unwrap_or(0),
                tx: p.get("TxBytes").and_then(|x| x.as_u64()).unwrap_or(0),
            }
        })
        .collect();
    out.sort_by(|a, b| a.name.cmp(&b.name));
    out
}

/// Route of a peer from its status: direct endpoint, else the relay.
pub fn peer_route(p: &Peer, hotspot: Option<(Ipv4Addr, u32)>) -> Route {
    if let Some(ip) = endpoint_ip(&p.cur_addr) {
        route_of(ip, hotspot)
    } else if !p.peer_relay.is_empty() {
        Route::Relay("peer".into())
    } else if !p.relay.is_empty() {
        Route::Relay(p.relay.clone())
    } else {
        Route::Unknown
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Ping {
    pub ms: f32,
    pub route: Route,
}

/// /localapi/v0/ping?type=disco -> latency and the path the pong took.
pub fn parse_ping(json: &str, hotspot: Option<(Ipv4Addr, u32)>) -> Option<Ping> {
    let v: serde_json::Value = serde_json::from_str(json).ok()?;
    if !s(&v, "Err").is_empty() {
        return None;
    }
    let secs = v.get("LatencySeconds")?.as_f64()?;
    let route = if let Some(ip) = endpoint_ip(&s(&v, "Endpoint")) {
        route_of(ip, hotspot)
    } else if !s(&v, "PeerRelay").is_empty() {
        Route::Relay("peer".into())
    } else {
        let code = s(&v, "DERPRegionCode");
        Route::Relay(if code.is_empty() { "derp".into() } else { code })
    };
    Some(Ping { ms: (secs * 1000.0) as f32, route })
}

/// One HTTP/1.0 request to tailscaled's local API (no auth needed for reads and pings).
async fn localapi(sock: &str, method: &str, path: &str) -> Option<String> {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    let req = async {
        let mut s = tokio::net::UnixStream::connect(sock).await.ok()?;
        let head = format!(
            "{method} {path} HTTP/1.0\r\nHost: local-tailscaled.sock\r\nSec-Tailscale: localapi\r\nContent-Length: 0\r\n\r\n"
        );
        s.write_all(head.as_bytes()).await.ok()?;
        let mut buf = vec![];
        s.read_to_end(&mut buf).await.ok()?;
        let text = String::from_utf8_lossy(&buf).into_owned();
        let (head, body) = text.split_once("\r\n\r\n")?;
        (head.split_whitespace().nth(1) == Some("200")).then(|| body.to_string())
    };
    tokio::time::timeout(Duration::from_secs(3), req).await.ok().flatten()
}

// ---- hotspot clients ---------------------------------------------------------------------------

/// Complete ARP entries inside the hotspot's subnet: (ip, mac).
pub fn parse_arp(s: &str, hotspot: Option<(Ipv4Addr, u32)>) -> Vec<(IpAddr, String)> {
    s.lines()
        .skip(1)
        .filter_map(|l| {
            let f: Vec<&str> = l.split_whitespace().collect();
            let ip: IpAddr = f.first()?.parse().ok()?;
            let complete = u32::from_str_radix(f.get(2)?.trim_start_matches("0x"), 16).ok()? & 0x2 != 0;
            let own = hotspot.map(|(h, _)| IpAddr::V4(h) == ip).unwrap_or(false);
            let mac = f.get(3)?.to_string();
            (complete && !own && in_net(ip, hotspot)).then_some((ip, mac))
        })
        .collect()
}

/// dnsmasq leases ("expiry mac ip hostname clientid") -> ip: hostname.
pub fn parse_leases(s: &str) -> HashMap<IpAddr, String> {
    s.lines()
        .filter_map(|l| {
            let f: Vec<&str> = l.split_whitespace().collect();
            let host = *f.get(3)?;
            (host != "*").then(|| Some((f.get(2)?.parse().ok()?, host.to_string())))?
        })
        .collect()
}

fn hotspot_leases() -> HashMap<IpAddr, String> {
    let Ok(dir) = std::fs::read_dir("/var/lib/NetworkManager") else { return HashMap::new() };
    dir.flatten()
        .filter(|e| e.file_name().to_string_lossy().ends_with(".leases"))
        .filter_map(|e| std::fs::read_to_string(e.path()).ok())
        .flat_map(|t| parse_leases(&t))
        .collect()
}

// ---- putting it together ---------------------------------------------------------------------

/// Apps last seen per device (Moonlight's TCP setup ends once the stream runs over UDP: the
/// label stays while the device is still connected).
const APP_MEMORY: Duration = Duration::from_secs(300);
const PING_EVERY: Duration = Duration::from_secs(10);
const PING_FRESH: Duration = Duration::from_secs(30);

type Pings = Arc<Mutex<HashMap<IpAddr, (Instant, Option<Ping>)>>>;

pub struct Tracker {
    sock: String,
    hotspot: Option<(Ipv4Addr, u32)>,
    pings: Pings,
    bytes: HashMap<String, (Instant, u64, u64)>,
    apps: HashMap<String, BTreeMap<String, Instant>>,
}

impl Tracker {
    pub fn new() -> Tracker {
        Tracker {
            sock: std::env::var("PI4_DASHBOARD_TAILSCALE_SOCKET").unwrap_or("/run/tailscale/tailscaled.sock".into()),
            hotspot: std::env::var("PI4_DASHBOARD_HOTSPOT").ok().and_then(|s| parse_net(&s)),
            pings: Default::default(),
            bytes: HashMap::new(),
            apps: HashMap::new(),
        }
    }

    pub async fn sample(&mut self) -> Vec<Link> {
        let now = Instant::now();
        let peers = match localapi(&self.sock, "GET", "/localapi/v0/status").await {
            Some(j) => parse_status(&j),
            None => vec![],
        };
        let socks = tcp_sockets();
        let conns = inbound(&socks);
        let arp = std::fs::read_to_string("/proc/net/arp").map(|a| parse_arp(&a, self.hotspot)).unwrap_or_default();
        let leases = if arp.is_empty() { HashMap::new() } else { hotspot_leases() };

        // Each connection belongs to a tailnet peer (by its Tailscale IP) or to a plain IP.
        let owner = |ip: IpAddr| -> String {
            peers.iter().find(|p| p.ips.contains(&ip)).map(|p| format!("ts:{}", p.name)).unwrap_or(format!("ip:{ip}"))
        };
        let mut rtt: HashMap<String, u32> = HashMap::new();
        let mut ssh_keys = vec![];
        let mut vnc_tunnel = false;
        for c in &conns {
            if c.remote.is_loopback() {
                vnc_tunnel |= c.local_port == 5900; // AVNC's SSH tunnel ends here
                continue;
            }
            let key = owner(c.remote);
            if c.local_port == 22 && !ssh_keys.contains(&key) {
                ssh_keys.push(key.clone());
            }
            self.apps.entry(key.clone()).or_default().insert(app_of(c.local_port), now);
            if let Some(r) = c.rtt_us.filter(|r| *r > 0) {
                let e = rtt.entry(key).or_insert(r);
                *e = (*e).min(r);
            }
        }
        if vnc_tunnel && ssh_keys.len() == 1 {
            self.apps.entry(ssh_keys[0].clone()).or_default().insert("vnc".into(), now);
        }
        for a in self.apps.values_mut() {
            a.retain(|_, t| now.duration_since(*t) < APP_MEMORY);
        }

        let mut links = vec![];
        // Tailnet devices: active ones (recent traffic) and any with a connection open.
        for p in &peers {
            let key = format!("ts:{}", p.name);
            let connected = conns.iter().any(|c| p.ips.contains(&c.remote));
            if !(p.active || connected) {
                self.bytes.remove(&key);
                continue;
            }
            let (tx_bps, rx_bps) = match self.bytes.get(&key) {
                Some((t, rx0, tx0)) => {
                    let dt = now.duration_since(*t).as_secs_f64().max(0.001);
                    (p.tx.saturating_sub(*tx0) as f64 / dt, p.rx.saturating_sub(*rx0) as f64 / dt)
                }
                None => (0.0, 0.0),
            };
            self.bytes.insert(key.clone(), (now, p.rx, p.tx));
            let ping = p.ips.first().and_then(|ip| self.ping(*ip, now));
            let route = ping.as_ref().map(|x| x.route.clone()).unwrap_or_else(|| peer_route(p, self.hotspot));
            links.push(Link {
                name: p.name.clone(),
                apps: self.apps_of(&key),
                route,
                rtt_ms: ping.map(|x| x.ms).or(rtt.get(&key).map(|r| *r as f32 / 1000.0)),
                tx_bps,
                rx_bps,
                tailscale: true,
            });
        }
        // Devices without Tailscale: TCP clients on the LAN/hotspot, and hotspot stations.
        let mut plain: Vec<IpAddr> = conns
            .iter()
            .map(|c| c.remote)
            .filter(|ip| !ip.is_loopback() && !peers.iter().any(|p| p.ips.contains(ip)))
            .chain(arp.iter().map(|(ip, _)| *ip))
            .collect();
        plain.sort();
        plain.dedup();
        for ip in plain {
            let key = format!("ip:{ip}");
            links.push(Link {
                name: leases.get(&ip).cloned().unwrap_or(ip.to_string()),
                apps: self.apps_of(&key),
                // A Tailscale address of a peer the status didn't list (yet): path unknown.
                route: if is_tailscale(ip) { Route::Unknown } else { route_of(ip, self.hotspot) },
                rtt_ms: rtt.get(&key).map(|r| *r as f32 / 1000.0),
                tx_bps: 0.0,
                rx_bps: 0.0,
                tailscale: false,
            });
        }
        links.sort_by(|a, b| a.route.rank().cmp(&b.route.rank()).then(a.name.cmp(&b.name)));
        links
    }

    fn apps_of(&self, key: &str) -> Vec<String> {
        let mut v: Vec<String> = self.apps.get(key).map(|a| a.keys().cloned().collect()).unwrap_or_default();
        // Streams first, then shells, then ports.
        v.sort_by_key(|a| match a.as_str() {
            "moonlight" => 0,
            "vnc" => 1,
            "ssh" => 2,
            _ => 3,
        });
        v
    }

    /// The latest ping result for `ip` (if fresh); starts a new ping in the background when due.
    fn ping(&self, ip: IpAddr, now: Instant) -> Option<Ping> {
        let mut map = self.pings.lock().ok()?;
        let entry = map.get(&ip).cloned();
        let due = entry.as_ref().map(|(t, _)| now.duration_since(*t) >= PING_EVERY).unwrap_or(true);
        if due {
            // Mark as started now, so a slow ping isn't started twice.
            map.insert(ip, (now, entry.as_ref().and_then(|e| e.1.clone())));
            let (pings, sock, hotspot) = (self.pings.clone(), self.sock.clone(), self.hotspot);
            tokio::spawn(async move {
                let res = localapi(&sock, "POST", &format!("/localapi/v0/ping?ip={ip}&type=disco"))
                    .await
                    .and_then(|j| parse_ping(&j, hotspot));
                if let Ok(mut m) = pings.lock() {
                    m.insert(ip, (Instant::now(), res));
                }
            });
        }
        entry.filter(|(t, _)| now.duration_since(*t) < PING_FRESH).and_then(|(_, p)| p)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const HOT: Option<(Ipv4Addr, u32)> = Some((Ipv4Addr::new(10, 42, 4, 1), 0xffff_ff00));

    #[test]
    fn addresses() {
        assert!(is_tailscale("100.77.73.126".parse().unwrap()));
        assert!(is_tailscale("fd7a:115c:a1e0::3f28:497f".parse().unwrap()));
        assert!(!is_tailscale("100.128.0.1".parse().unwrap()));
        assert_eq!(parse_net("10.42.4.1/24"), HOT);
        assert_eq!(route_of("10.42.4.23".parse().unwrap(), HOT), Route::Hotspot);
        assert_eq!(route_of("192.168.1.5".parse().unwrap(), HOT), Route::Lan);
        assert_eq!(route_of("10.42.5.2".parse().unwrap(), HOT), Route::Lan);
        assert_eq!(route_of("fe80::1".parse().unwrap(), HOT), Route::Lan);
        assert_eq!(route_of("81.40.1.2".parse().unwrap(), HOT), Route::Direct);
        assert_eq!(route_of("10.42.4.23".parse().unwrap(), None), Route::Lan);
    }

    // Trimmed from a real `tailscale status --json` / LocalAPI reply.
    const STATUS: &str = r#"{"Self":{"HostName":"izels-pi4"},"Peer":{
      "nodekey:a":{"HostName":"localhost","DNSName":"zfold4.tail1234.ts.net.","TailscaleIPs":["100.125.100.7","fd7a:115c:a1e0::501:6407"],
        "Active":true,"Online":true,"CurAddr":"192.168.1.40:41641","Relay":"ams","RxBytes":1000,"TxBytes":5000},
      "nodekey:b":{"HostName":"Quest 3","DNSName":"quest-3.tail1234.ts.net.","TailscaleIPs":["100.77.73.126"],
        "Active":false,"Online":true,"CurAddr":"","Relay":"mad","PeerRelay":"","RxBytes":0,"TxBytes":0}}}"#;

    #[test]
    fn status_peers_and_routes() {
        let p = parse_status(STATUS);
        assert_eq!(p.len(), 2);
        assert_eq!(p[0].name, "quest-3");
        assert_eq!(p[1].name, "zfold4", "MagicDNS name, not Android's \"localhost\"");
        assert!(p[1].active && p[1].ips.contains(&"100.125.100.7".parse().unwrap()));
        assert_eq!(p[1].tx, 5000);
        assert_eq!(peer_route(&p[1], HOT), Route::Lan);
        assert_eq!(peer_route(&p[0], HOT), Route::Relay("mad".into()));
        assert!(parse_status("not json").is_empty());
    }

    #[test]
    fn pings() {
        let relay = r#"{"IP":"100.77.73.126","Err":"","LatencySeconds":0.307897229,"Endpoint":"","PeerRelay":"","DERPRegionID":19,"DERPRegionCode":"mad"}"#;
        assert_eq!(parse_ping(relay, HOT), Some(Ping { ms: 307.89722, route: Route::Relay("mad".into()) }));
        let direct = r#"{"Err":"","LatencySeconds":0.0042,"Endpoint":"10.42.4.23:41641","DERPRegionCode":""}"#;
        let p = parse_ping(direct, HOT).unwrap();
        assert_eq!(p.route, Route::Hotspot);
        assert!((p.ms - 4.2).abs() < 0.01);
        assert_eq!(parse_ping(r#"{"Err":"timeout","LatencySeconds":0}"#, HOT), None);
    }

    #[test]
    fn hotspot_clients() {
        let arp = "IP address       HW type     Flags       HW address            Mask     Device
10.42.4.23       0x1         0x2         aa:bb:cc:dd:ee:01     *        wlan0
10.42.4.24       0x1         0x0         00:00:00:00:00:00     *        wlan0
10.42.4.1        0x1         0x2         aa:bb:cc:dd:ee:02     *        wlan0
192.168.1.1      0x1         0x2         aa:bb:cc:dd:ee:03     *        eth0
";
        assert_eq!(parse_arp(arp, HOT), vec![("10.42.4.23".parse().unwrap(), "aa:bb:cc:dd:ee:01".to_string())]);
        assert!(parse_arp(arp, None).is_empty(), "no hotspot configured: no hotspot clients");
        let leases =
            "1764500000 aa:bb:cc:dd:ee:01 10.42.4.23 fairphone6 01:aa\n1764500000 aa:bb:cc:dd:ee:09 10.42.4.30 * *\n";
        let l = parse_leases(leases);
        assert_eq!(l.get(&"10.42.4.23".parse().unwrap()).map(String::as_str), Some("fairphone6"));
        assert_eq!(l.len(), 1);
    }

    /// A sock_diag reply as the kernel lays it out: header, inet_diag_msg, INET_DIAG_INFO.
    fn diag_msg(state: u8, lport: u16, rip: [u8; 4], rtt_us: u32) -> Vec<u8> {
        let mut m = vec![0u8; 72];
        m[0] = libc::AF_INET as u8;
        m[1] = state;
        m[4..6].copy_from_slice(&lport.to_be_bytes());
        m[6..8].copy_from_slice(&50000u16.to_be_bytes());
        m[8..12].copy_from_slice(&[10, 42, 4, 1]);
        m[24..28].copy_from_slice(&rip);
        let info_len = 4 + 104;
        let mut attr = vec![0u8; info_len];
        attr[0..2].copy_from_slice(&(info_len as u16).to_ne_bytes());
        attr[2..4].copy_from_slice(&INET_DIAG_INFO.to_ne_bytes());
        attr[4 + TCPI_RTT..4 + TCPI_RTT + 4].copy_from_slice(&rtt_us.to_ne_bytes());
        m.extend(attr);
        let mut h = vec![0u8; 16];
        h[0..4].copy_from_slice(&((16 + m.len()) as u32).to_ne_bytes());
        h[4..6].copy_from_slice(&SOCK_DIAG_BY_FAMILY.to_ne_bytes());
        h.extend(m);
        h
    }

    #[test]
    fn sock_diag_replies() {
        let mut buf = diag_msg(TCP_LISTEN, 22, [0, 0, 0, 0], 0);
        buf.extend(diag_msg(TCP_ESTABLISHED, 22, [10, 42, 4, 23], 3_100));
        buf.extend(diag_msg(TCP_ESTABLISHED, 41000, [1, 1, 1, 1], 20_000)); // outgoing: not inbound
        let mut socks = vec![];
        assert!(parse_diag(&buf, &mut socks), "no DONE yet");
        assert_eq!(socks.len(), 3);
        let inb = inbound(&socks);
        assert_eq!(inb.len(), 1);
        assert_eq!(inb[0].remote, "10.42.4.23".parse::<IpAddr>().unwrap());
        assert_eq!(inb[0].rtt_us, Some(3_100));
        let mut done = vec![0u8; 16];
        done[0..4].copy_from_slice(&16u32.to_ne_bytes());
        done[4..6].copy_from_slice(&NLMSG_DONE.to_ne_bytes());
        assert!(!parse_diag(&done, &mut socks));
    }

    #[test]
    fn real_sockets_dump_works_unprivileged() {
        // Whatever this machine has: the dump must parse and every inbound socket be established.
        let socks = tcp_sockets();
        assert!(inbound(&socks).iter().all(|s| !s.listen));
    }

    #[test]
    fn apps() {
        assert_eq!(app_of(22), "ssh");
        assert_eq!(app_of(47984), "moonlight");
        assert_eq!(app_of(5173), ":5173");
    }
}
