//! sos-dashboard: a status dashboard for a small SPI screen (MHS 3.5", 480x320) on the Pi.
//!
//!   sos-dashboard                          draw on the SPI panel's framebuffer, once a second
//!   sos-dashboard --fb /dev/fb0            any framebuffer
//!   sos-dashboard --out shot.ppm --once    render one frame to a PPM image (--demo: sample data)
//!   sos-dashboard --print --once           the same data as text
//!   sos-dashboard --wayland                a window (the Fairphone's dashboard; feature "wayland")
//!
//! Fonts: --font/--font-bold or $SOS_DASHBOARD_FONT/$SOS_DASHBOARD_FONT_BOLD (the Nix package sets them).

mod collect;
mod fb;
mod fmt;
mod links;
mod model;
mod render;
mod view;
#[cfg(feature = "wayland")]
mod wl;

use std::path::PathBuf;
use std::time::Duration;

use anyhow::{bail, Context, Result};

#[derive(Debug)]
struct Args {
    fb: Option<PathBuf>,
    out: Option<PathBuf>,
    name: String,
    font: PathBuf,
    font_bold: PathBuf,
    size: Option<(usize, usize)>,
    once: bool,
    demo: bool,
    print: bool,
    wayland: bool,
}

fn hostname() -> String {
    std::fs::read_to_string("/proc/sys/kernel/hostname").map(|s| s.trim().to_string()).unwrap_or_default()
}

fn args() -> Result<Args> {
    let mut a = Args {
        fb: None,
        out: None,
        name: hostname(),
        font: std::env::var_os("SOS_DASHBOARD_FONT").map(PathBuf::from).unwrap_or_default(),
        font_bold: std::env::var_os("SOS_DASHBOARD_FONT_BOLD").map(PathBuf::from).unwrap_or_default(),
        size: None,
        once: false,
        demo: false,
        print: false,
        wayland: false,
    };
    let mut it = std::env::args().skip(1);
    while let Some(x) = it.next() {
        let mut val = || it.next().with_context(|| format!("{x} needs a value"));
        match x.as_str() {
            "--fb" => a.fb = Some(val()?.into()),
            "--out" => a.out = Some(val()?.into()),
            "--name" => a.name = val()?,
            "--font" => a.font = val()?.into(),
            "--font-bold" => a.font_bold = val()?.into(),
            "--size" => {
                let v = val()?;
                let (w, h) = v.split_once('x').context("--size WxH")?;
                a.size = Some((w.parse()?, h.parse()?));
            }
            "--once" => a.once = true,
            "--demo" => a.demo = true,
            "--print" => a.print = true,
            "--wayland" => a.wayland = true,
            "-h" | "--help" => {
                println!("see the top of pkgs/sos-rust/crates/sos-dashboard/src/main.rs");
                std::process::exit(0);
            }
            _ => bail!("unknown argument {x}"),
        }
    }
    Ok(a)
}

fn print(s: &model::Snapshot) {
    println!("{} {} up {}", s.name, fmt::hm(&s.clock), fmt::span(s.uptime_s));
    println!(
        "cpu {:.0}% load {:.2} temp {:?} undervoltage {}",
        s.cpu.usage_pct, s.cpu.load1, s.cpu.temp_c, s.cpu.undervoltage
    );
    println!("gpu {:?} outputs {:?}", s.gpu.busy_pct, s.gpu.outputs);
    println!("mem {}", fmt::usage(s.mem.used, s.mem.total));
    println!("disk {}", fmt::usage(s.disk.space.used, s.disk.space.total));
    println!(
        "net {:?} {} signal {:?} ip {:?} tailscale {:?} ↑{} ↓{}",
        s.net.kind, s.net.name, s.net.signal_pct, s.net.ip, s.net.tailscale_ip,
        fmt::rate(s.net.tx_bps), fmt::rate(s.net.rx_bps)
    );
    if let Some(h) = &s.net.hotspot {
        println!("hotspot {h}");
    }
    if let Some(p) = &s.pairing {
        println!("pairing {} code {} {}s (SUPER+Y / bt-accept)", p.name, p.code, p.secs_left);
    }
    let devs: Vec<&str> = s.bt.connected.iter().map(|d| d.name.as_str()).collect();
    println!(
        "bt present {} powered {} alias {} paired {} connected {:?}",
        s.bt.present, s.bt.powered, s.bt.alias, s.bt.paired, devs
    );
    for l in &s.links {
        println!(
            "link {} route {} rtt {} apps {} up {} down {}",
            l.name,
            l.route.word().replace(' ', "-"),
            l.rtt_ms.map(|m| format!("{m:.1}ms")).unwrap_or("-".into()),
            if l.apps.is_empty() { "-".into() } else { l.apps.join(",") },
            fmt::rate(l.tx_bps).replace(' ', ""),
            fmt::rate(l.rx_bps).replace(' ', ""),
        );
    }
    for u in &s.users {
        println!(
            "user {} sessions {} kinds {} since {} active {} locked {} last-command {:?}",
            u.name,
            u.sessions,
            u.kinds.join(","),
            u.first_login,
            u.last_active,
            u.locked,
            u.last_command.as_deref().unwrap_or("")
        );
    }
}

#[tokio::main(flavor = "current_thread")]
async fn main() -> Result<()> {
    let a = args()?;
    let mut fonts = render::Fonts::load(
        &std::fs::read(&a.font).with_context(|| format!("font {:?} (set --font or $SOS_DASHBOARD_FONT)", a.font))?,
        &std::fs::read(&a.font_bold).with_context(|| format!("bold font {:?}", a.font_bold))?,
    )?;

    if a.wayland {
        #[cfg(feature = "wayland")]
        return wl::run(fonts, a.name, a.demo);
        #[cfg(not(feature = "wayland"))]
        bail!("--wayland: built without the \"wayland\" feature");
    }

    let mut screen = match (&a.out, &a.fb) {
        (Some(_), _) => None,
        (None, Some(p)) => Some(fb::Framebuffer::open(p)?),
        (None, None) if a.print => None,
        (None, None) => {
            let (p, _) = fb::find_panel().context("no SPI panel framebuffer (looked for fb_ili9486 & co.)")?;
            Some(fb::Framebuffer::open(&p)?)
        }
    };
    if let Some(s) = &screen {
        let moved = s.release_consoles();
        eprintln!("sos-dashboard: {}x{} framebuffer (fb{:?}), moved {moved} console(s) off it", s.width, s.height, s.index);
    }
    let (w, h) = a.size.or(screen.as_ref().map(|s| (s.width, s.height))).unwrap_or((480, 320));

    let mut sampler = collect::Sampler::new(a.name.clone()).await;
    if !a.demo {
        sampler.sample().await; // first sample primes the rate counters
                                // (also gives the first Tailscale pings time to answer: ~5 ms direct, ~300 ms relayed)
        tokio::time::sleep(Duration::from_millis(if a.once { 2100 } else { 500 })).await;
    }
    let mut tick = tokio::time::interval(Duration::from_secs(1));
    loop {
        tick.tick().await;
        let snap = if a.demo { model::Snapshot::demo() } else { sampler.sample().await };
        if a.print {
            print(&snap);
        }
        if a.out.is_some() || screen.is_some() {
            let canvas = view::draw(&snap, &mut fonts, w, h);
            if let Some(out) = &a.out {
                std::fs::write(out, canvas.ppm()).with_context(|| format!("{}", out.display()))?;
            }
            if let Some(s) = screen.as_mut() {
                s.present(&canvas)?;
            }
        }
        if a.once {
            return Ok(());
        }
    }
}
