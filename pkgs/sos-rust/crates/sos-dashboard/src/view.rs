//! The dashboard's look. Layout is CSS flexbox (taffy), in logical units scaled to the
//! screen (a 480x320 panel is 1:1; a phone ~3.5x), one of two arrangements:
//!
//!   landscape                                   portrait
//!   ┌ izels-pi4 ▮81% ────────┐ 14:32:07        ┌ izels-pi4      ▮81% ┐
//!   │ CPU │ GPU │ MEM │ DISK   │                │ 14:32:07   Sun 29 Nov │
//!   │ WI-FI          │ BLUETOOTH│                │ CPU      │ GPU       │
//!   │ USERS + REMOTE (the rest)│                │ MEM      │ DISK      │
//!                                               │ WI-FI                │
//!                                               │ BLUETOOTH            │
//!                                               │ USERS + REMOTE       │
//!
//! Colours: the "Parrots of Paradise" base16 scheme (static/parrots-of-paradise.yaml), the
//! same as the terminal and tmux.

use taffy::prelude::*;

use crate::fmt;
use crate::model::*;
use crate::render::{Canvas, Fonts, Rect as Box2, Rgb};

pub mod color {
    use super::Rgb;
    pub const BG: Rgb = 0x000E14; // base00
    pub const CARD: Rgb = 0x0c241e; // base01
    pub const TRACK: Rgb = 0x10302b; // base02
    pub const MUTED: Rgb = 0x5E6E5E; // base03
    pub const TEXT: Rgb = 0xD6E3C6; // base05
    pub const BRIGHT: Rgb = 0xF5F9F5; // base07
    pub const RED: Rgb = 0xEF5D32; // base08
    pub const ORANGE: Rgb = 0xEFAA32; // base09
    pub const YELLOW: Rgb = 0xFFD580; // base0A
    pub const GREEN: Rgb = 0x3a9d4b; // base0B
    pub const CYAN: Rgb = 0x7DAF9C; // base0C
    pub const BLUE: Rgb = 0x85B1DD; // base0D
    pub const PURPLE: Rgb = 0xB389D6; // base0E
    pub const SPARK: Rgb = 0x1f5a3a; // base0B, dimmed on the card: charts stay behind the text
    pub const SUBTLE: Rgb = 0x93A08C; // between base03 and base05: secondary text over charts
    pub const SPARK_READ: Rgb = 0x447a6c; // base0C, dimmed: disk reads
    pub const SPARK_WRITE: Rgb = 0x8a6635; // base09, dimmed: disk writes
    pub const SPARK_BATT: Rgb = 0x6b5a2e; // base0A, dimmed: charge history while on battery
    pub const SPARK_TX: Rgb = 0x4d7f72; // base0C, dimmed: upload line over the download area
}
use color::*;

/// Gauge colour by load: calm green, yellow when busy, red when close to full.
pub fn level(pct: f32) -> Rgb {
    match pct {
        p if p >= 85.0 => RED,
        p if p >= 60.0 => YELLOW,
        _ => GREEN,
    }
}

fn temp_color(c: f32) -> Rgb {
    match c {
        t if t >= 80.0 => RED,
        t if t >= 70.0 => ORANGE,
        _ => TEXT,
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
enum Widget {
    Title,
    Clock,
    Cpu,
    Gpu,
    Mem,
    Disk,
    Net,
    Bluetooth,
    Users,
}

const PAD: f32 = 6.0;
const GAP: f32 = 6.0;

fn card(grow: f32) -> Style {
    Style {
        flex_grow: grow,
        flex_basis: length(0.0),
        min_size: Size { width: length(0.0), height: auto() },
        ..Default::default()
    }
}

fn row(height: Option<f32>, grow: f32) -> Style {
    Style {
        flex_direction: FlexDirection::Row,
        gap: Size { width: length(GAP), height: length(0.0) },
        size: Size { width: percent(1.0), height: height.map(length).unwrap_or(auto()) },
        flex_grow: grow,
        flex_shrink: 0.0,
        ..Default::default()
    }
}

/// Where each widget goes on a `w`×`h` (logical) screen: portrait when it's taller than wide.
fn layout(w: f32, h: f32) -> Vec<(Widget, Box2)> {
    let mut t: TaffyTree<Widget> = TaffyTree::new();
    let row_of = |t: &mut TaffyTree<Widget>, height: Option<f32>, cells: &[(Widget, Style)]| {
        let kids: Vec<_> =
            cells.iter().map(|(wd, st)| t.new_leaf_with_context(st.clone(), *wd).expect("leaf")).collect();
        t.new_with_children(row(height, if height.is_none() { 1.0 } else { 0.0 }), &kids).expect("row")
    };
    let rows = if h > w {
        vec![
            row_of(&mut t, Some(48.0), &[(Widget::Title, card(1.0))]),
            row_of(&mut t, Some(38.0), &[(Widget::Clock, card(1.0))]),
            row_of(&mut t, Some(68.0), &[(Widget::Cpu, card(1.0)), (Widget::Gpu, card(1.0))]),
            row_of(&mut t, Some(68.0), &[(Widget::Mem, card(1.0)), (Widget::Disk, card(1.0))]),
            row_of(&mut t, Some(72.0), &[(Widget::Net, card(1.0))]),
            row_of(&mut t, Some(70.0), &[(Widget::Bluetooth, card(1.0))]),
            row_of(&mut t, None, &[(Widget::Users, card(1.0))]),
        ]
    } else {
        let clock =
            Style { size: Size { width: length(146.0), height: auto() }, flex_shrink: 0.0, ..Default::default() };
        vec![
            row_of(&mut t, Some(48.0), &[(Widget::Title, card(1.0)), (Widget::Clock, clock)]),
            row_of(
                &mut t,
                Some(70.0),
                &[Widget::Cpu, Widget::Gpu, Widget::Mem, Widget::Disk].map(|wd| (wd, card(1.0))),
            ),
            row_of(&mut t, Some(76.0), &[(Widget::Net, card(3.0)), (Widget::Bluetooth, card(2.0))]),
            row_of(&mut t, None, &[(Widget::Users, card(1.0))]),
        ]
    };
    let root = t
        .new_with_children(
            Style {
                flex_direction: FlexDirection::Column,
                gap: Size { width: length(0.0), height: length(GAP) },
                padding: taffy::Rect { left: length(8.0), right: length(8.0), top: length(6.0), bottom: length(8.0) },
                size: Size { width: length(w), height: length(h) },
                ..Default::default()
            },
            &rows,
        )
        .expect("root");
    t.compute_layout(root, Size { width: AvailableSpace::Definite(w), height: AvailableSpace::Definite(h) })
        .expect("layout");

    // Absolute positions: taffy's are relative to the parent.
    let mut out = vec![];
    let mut stack = vec![(root, 0.0f32, 0.0f32)];
    while let Some((n, ox, oy)) = stack.pop() {
        let l = t.layout(n).expect("node");
        let (x, y) = (ox + l.location.x, oy + l.location.y);
        if let Some(wd) = t.get_node_context(n) {
            out.push((*wd, Box2 { x, y, w: l.size.width, h: l.size.height }));
        }
        for c in t.children(n).expect("children") {
            stack.push((c, x, y));
        }
    }
    out
}

/// Draw the whole dashboard.
pub fn draw(s: &Snapshot, f: &mut Fonts, w: usize, h: usize) -> Canvas {
    // 320 logical units across the short side: the panel 1:1, bigger screens sharper.
    let k = (w.min(h) as f32 / 320.0).max(1.0);
    let mut c = Canvas::scaled(w, h, BG, k);
    let (lw, lh) = c.logical();
    let pairing = s.pairing.clone();
    for (wd, r) in layout(lw, lh) {
        match wd {
            Widget::Title => title(&mut c, f, r, s),
            Widget::Clock => clock(&mut c, f, r, s),
            Widget::Cpu => cpu(&mut c, f, r, &s.cpu, &s.charts.cpu),
            Widget::Gpu => gpu(&mut c, f, r, &s.gpu, &s.charts.gpu),
            Widget::Mem => {
                let p = fmt::pct(s.mem.used, s.mem.total);
                gauge(&mut c, f, r, "MEM", p, &fmt::usage(s.mem.used, s.mem.total), TEXT, &s.charts.mem);
            }
            Widget::Disk => disk(&mut c, f, r, &s.disk, &s.charts),
            Widget::Net => net(&mut c, f, r, &s.net, &s.charts),
            Widget::Bluetooth => bluetooth(&mut c, f, r, &s.bt),
            Widget::Users => users(&mut c, f, r, s),
        }
    }
    if let Some(p) = &pairing {
        pairing_banner(&mut c, f, lw, p);
    }
    c
}

/// Card background + small caps label; returns the content area.
fn frame(c: &mut Canvas, f: &mut Fonts, r: Box2, label: &str) -> Box2 {
    c.rounded(r, 6.0, CARD);
    c.text(f, r.x + PAD, r.y + 5.0, label, 10.0, true, MUTED);
    Box2 { x: r.x + PAD, y: r.y + 18.0, w: r.w - 2.0 * PAD, h: r.h - 18.0 - PAD }
}

fn charge_color(b: &Battery) -> Rgb {
    match b.state {
        Charge::Charging | Charge::Full => GREEN,
        Charge::NotCharging => CYAN,
        _ if b.percent <= 15.0 => RED,
        _ => YELLOW,
    }
}

/// A battery glyph: outline, fill to `pct`, the nub on the right.
fn battery_icon(c: &mut Canvas, x: f32, y: f32, pct: f32, col: Rgb) {
    let (w, h) = (22.0, 11.0);
    c.rounded(Box2 { x, y, w, h }, 2.5, col);
    c.rounded(Box2 { x: x + 1.5, y: y + 1.5, w: w - 3.0, h: h - 3.0 }, 1.5, CARD);
    let fill = (w - 5.0) * (pct / 100.0).clamp(0.0, 1.0);
    if fill > 0.0 {
        c.rounded(Box2 { x: x + 2.5, y: y + 2.5, w: fill, h: h - 5.0 }, 1.0, col);
    }
    c.rounded(Box2 { x: x + w + 0.5, y: y + 3.5, w: 2.0, h: 4.0 }, 1.0, col);
}

/// The machine's card: its name, uptime + Tailscale address, and its power: battery level,
/// charging state, time left and the charge history behind (laptops/phones), or the supply
/// voltage check (the Pi), or nothing (no sensor).
fn title(c: &mut Canvas, f: &mut Fonts, r: Box2, s: &Snapshot) {
    c.rounded(r, 6.0, CARD);
    if let Some(b) = &s.battery {
        let spark = if matches!(b.state, Charge::Charging | Charge::Full) { SPARK } else { SPARK_BATT };
        c.sparkline(chart_area(r), &s.charts.battery, spark, true);
    }
    let x = r.x + PAD;
    // Right: power.
    let right = r.x + r.w - PAD;
    let mut block = 0.0;
    match (&s.battery, s.power_ok) {
        (Some(b), _) => {
            let col = charge_color(b);
            battery_icon(c, right - 25.0, r.y + 6.0, b.percent, col);
            let pct = format!("{:.0}%", b.percent);
            let pw = c.measure(f, &pct, 14.0, true);
            c.text(f, right - 30.0 - pw, r.y + 3.0, &pct, 14.0, true, col);
            let state = match (b.state, b.time_left_s) {
                (Charge::Charging, Some(t)) => format!("charging · full in {}", fmt::span(t)),
                (Charge::Charging, None) => "charging".into(),
                (Charge::Discharging, Some(t)) => format!("on battery · {} left", fmt::span(t)),
                (Charge::Discharging, None) => "on battery".into(),
                (Charge::Full, _) => "full · plugged in".into(),
                (Charge::NotCharging, _) => "plugged in".into(),
                (Charge::Unknown, _) => String::new(),
            };
            let sw = c.measure(f, &state, 10.0, false);
            c.text(f, right - sw, r.y + 30.0, &state, 10.0, false, SUBTLE);
            block = (30.0 + pw).max(sw);
        }
        (None, Some(false)) => {
            let w = c.measure(f, "LOW POWER", 10.0, true) + 12.0;
            c.rounded(Box2 { x: right - w, y: r.y + 6.0, w, h: 16.0 }, 4.0, RED);
            c.text(f, right - w + 6.0, r.y + 8.0, "LOW POWER", 10.0, true, BRIGHT);
            let hint = "check the power supply";
            let hw = c.measure(f, hint, 10.0, false);
            c.text(f, right - hw, r.y + 30.0, hint, 10.0, false, SUBTLE);
            block = w.max(hw);
        }
        (None, Some(true)) => {
            let w = c.measure(f, "power ok", 10.0, false);
            c.dot(right - w - 7.0, r.y + 12.0, 3.0, GREEN);
            c.text(f, right - w, r.y + 6.0, "power ok", 10.0, false, MUTED);
            block = w + 10.0;
        }
        (None, None) => {}
    }
    // Left: who this is.
    let room = r.w - 2.0 * PAD - block - 8.0;
    c.text_fit(f, x, r.y + 3.0, &s.name, 22.0, true, BLUE, room.max(r.w * 0.5));
    let mut sub = format!("up {}", fmt::span(s.uptime_s));
    if let Some(ip) = &s.net.tailscale_ip {
        sub += &format!(" · ts {ip}");
    }
    c.text_fit(f, x, r.y + 30.0, &sub, 10.0, false, MUTED, room);
}

fn clock(c: &mut Canvas, f: &mut Fonts, r: Box2, s: &Snapshot) {
    let hm = fmt::hm(&s.clock);
    let sec = format!(":{:02}", s.clock.second);
    let date = fmt::date(&s.clock);
    let (wh, ws) = (c.measure(f, &hm, 30.0, true), c.measure(f, &sec, 14.0, false));
    let wd = c.measure(f, &date, 11.0, false);
    if r.w > r.h * 5.0 {
        // A wide, short strip (portrait): time on the left, date on the right.
        c.text(f, r.x + 2.0, r.y - 2.0, &hm, 30.0, true, BRIGHT);
        c.text(f, r.x + 2.0 + wh, r.y + 13.0, &sec, 14.0, false, MUTED);
        c.text(f, r.x + r.w - wd - 2.0, r.y + 15.0, &date, 11.0, false, YELLOW);
        return;
    }
    let x = r.x + r.w - wh - ws;
    c.text(f, x, r.y - 3.0, &hm, 30.0, true, BRIGHT);
    c.text(f, x + wh, r.y + 12.0, &sec, 14.0, false, MUTED);
    c.text(f, r.x + r.w - wd, r.y + 31.0, &date, 11.0, false, YELLOW);
}

/// The chart behind a card's numbers: its lower 70%, inset from the rounded corners.
fn chart_area(r: Box2) -> Box2 {
    Box2 { x: r.x + 3.0, y: r.y + r.h * 0.3, w: r.w - 6.0, h: r.h * 0.7 - 2.0 }
}

/// Label, big value, bar, one line of detail, history chart behind.
#[allow(clippy::too_many_arguments)]
fn gauge(
    c: &mut Canvas,
    f: &mut Fonts,
    r: Box2,
    label: &str,
    pct: f32,
    detail: &str,
    detail_color: Rgb,
    chart: &[f32],
) {
    let a = frame(c, f, r, label);
    c.sparkline(chart_area(r), chart, SPARK, true);
    c.text(f, a.x, a.y - 2.0, &format!("{pct:.0}%"), 18.0, true, level(pct));
    c.bar(Box2 { x: a.x, y: a.y + 21.0, w: a.w, h: 4.0 }, pct / 100.0, level(pct), TRACK);
    c.text_fit(f, a.x, a.y + 29.0, detail, 10.0, false, detail_color, a.w);
}

fn cpu(c: &mut Canvas, f: &mut Fonts, r: Box2, cpu: &Cpu, chart: &[f32]) {
    let a = frame(c, f, r, "CPU");
    c.sparkline(chart_area(r), chart, SPARK, true);
    c.text(f, a.x, a.y - 2.0, &format!("{:.0}%", cpu.usage_pct), 18.0, true, level(cpu.usage_pct));
    c.bar(Box2 { x: a.x, y: a.y + 21.0, w: a.w, h: 4.0 }, cpu.usage_pct / 100.0, level(cpu.usage_pct), TRACK);
    let mut x = a.x;
    if let Some(t) = cpu.temp_c {
        x += c.text(f, x, a.y + 29.0, &format!("{t:.0}°C "), 10.0, true, temp_color(t));
    }
    let mut rest = format!("[{:.2}]", cpu.load1);
    if let Some(mhz) = cpu.freq_mhz {
        rest = format!("{:.1}G {rest}", mhz as f32 / 1000.0);
    }
    c.text_fit(f, x, a.y + 29.0, &rest, 10.0, false, TEXT, a.x + a.w - x);
}

fn gpu(c: &mut Canvas, f: &mut Fonts, r: Box2, g: &Gpu, chart: &[f32]) {
    let detail = if g.outputs.is_empty() { "no display".to_string() } else { g.outputs.join(" ") };
    match g.busy_pct {
        Some(p) => gauge(c, f, r, "GPU", p, &detail, if g.outputs.is_empty() { MUTED } else { TEXT }, chart),
        None => {
            let a = frame(c, f, r, "GPU");
            c.text(f, a.x, a.y - 2.0, "–", 18.0, true, MUTED);
            c.text_fit(f, a.x, a.y + 29.0, &detail, 10.0, false, MUTED, a.w);
        }
    }
}

fn disk(c: &mut Canvas, f: &mut Fonts, r: Box2, d: &Disk, charts: &Charts) {
    let p = fmt::pct(d.space.used, d.space.total);
    let a = frame(c, f, r, "DISK");
    // Used space over time (filled), reads and writes over it as lines.
    c.sparkline(chart_area(r), &charts.disk, SPARK, true);
    let io = Box2 { x: r.x + 3.0, y: r.y + r.h * 0.55, w: r.w - 6.0, h: r.h * 0.45 - 2.0 };
    c.sparkline(io, &charts.disk_read, SPARK_READ, false);
    c.sparkline(io, &charts.disk_write, SPARK_WRITE, false);
    c.text(f, a.x, a.y - 2.0, &format!("{p:.0}%"), 18.0, true, level(p));
    // Activity marker: a small dot while the card is being read/written.
    if d.read_bps + d.write_bps > 4096.0 {
        c.dot(a.x + a.w - 4.0, a.y + 6.0, 3.0, CYAN);
    }
    c.bar(Box2 { x: a.x, y: a.y + 21.0, w: a.w, h: 4.0 }, p / 100.0, level(p), TRACK);
    c.text_fit(f, a.x, a.y + 29.0, &fmt::usage(d.space.used, d.space.total), 10.0, false, TEXT, a.w);
}

fn net(c: &mut Canvas, f: &mut Fonts, r: Box2, n: &Net, charts: &Charts) {
    let label = match n.kind {
        LinkKind::Wifi => "WI-FI",
        LinkKind::Wired => "WIRED",
        LinkKind::None => "NETWORK",
    };
    let a = frame(c, f, r, label);
    // Throughput behind the text: download filled, upload as a line, on one scale.
    c.sparkline(chart_area(r), &charts.net_rx, SPARK, true);
    c.sparkline(chart_area(r), &charts.net_tx, SPARK_TX, false);
    if n.kind == LinkKind::None {
        c.text(f, a.x, a.y, "offline", 14.0, true, RED);
        c.text_fit(f, a.x, a.y + 20.0, "Bluetooth: pair izels-pi4", 10.0, false, MUTED, a.w);
        return;
    }
    if let Some(sig) = n.signal_pct {
        let lvl = match sig {
            0..=24 => 1,
            25..=49 => 2,
            50..=74 => 3,
            _ => 4,
        };
        let on = if sig < 25 { ORANGE } else { GREEN };
        c.signal(r.x + r.w - PAD - 15.0, r.y + 5.0, 10.0, lvl, on, TRACK);
    }
    // "SSID (72%)" — the status bar's network format.
    let head = match n.signal_pct {
        Some(sig) => format!("{} ({sig}%)", n.name),
        None => n.name.clone(),
    };
    c.text_fit(f, a.x, a.y - 1.0, &head, 14.0, true, TEXT, a.w);
    let x = a.x + c.text(f, a.x, a.y + 18.0, &format!("↑{}", fmt::rate(n.tx_bps)), 11.0, false, CYAN);
    c.text(f, x + 10.0, a.y + 18.0, &format!("↓{}", fmt::rate(n.rx_bps)), 11.0, false, CYAN);
    let mut parts = vec![];
    if let Some(fq) = n.freq_mhz {
        parts.push(fmt::band(fq).to_string());
    }
    if let Some(b) = n.bitrate_mbps {
        parts.push(format!("{b} Mb/s"));
    }
    if let Some(ip) = &n.ip {
        parts.push(ip.clone());
    }
    // The Pi's own Wi-Fi network, when it's on: how anyone looking at the Pi can join it.
    match &n.hotspot {
        Some(h) => c.text_fit(f, a.x, a.y + 34.0, h, 10.0, true, GREEN, a.w),
        None => c.text_fit(f, a.x, a.y + 34.0, &parts.join(" · "), 10.0, false, SUBTLE, a.w),
    };
}

/// A Bluetooth pairing request, over the top of the screen: the code to compare with the phone,
/// and how to accept. Drawn last, so nothing covers it.
fn pairing_banner(c: &mut Canvas, f: &mut Fonts, w: f32, p: &Pairing) {
    let r = Box2 { x: 8.0, y: 6.0, w: w - 16.0, h: 48.0 };
    c.rounded(r, 6.0, PURPLE);
    let dark = BG;
    c.text(f, r.x + PAD, r.y + 4.0, "BLUETOOTH PAIRING", 10.0, true, dark);
    let code_w = if p.code.is_empty() { 0.0 } else { c.measure(f, &p.code, 26.0, true) };
    c.text_fit(f, r.x + PAD, r.y + 17.0, &p.name, 16.0, true, BRIGHT, r.w - 2.0 * PAD - code_w - 12.0);
    let hint = format!("SUPER+Y accepts · {}s", p.secs_left);
    c.text_fit(f, r.x + PAD, r.y + 35.0, &hint, 10.0, false, dark, r.w - 2.0 * PAD - code_w - 12.0);
    if !p.code.is_empty() {
        c.text(f, r.x + r.w - PAD - code_w, r.y + 8.0, &p.code, 26.0, true, BRIGHT);
    }
}

fn bluetooth(c: &mut Canvas, f: &mut Fonts, r: Box2, b: &Bluetooth) {
    let a = frame(c, f, r, "BLUETOOTH");
    let state = match (b.present, b.powered, b.connected.is_empty()) {
        (false, _, _) => MUTED,
        (true, false, _) => MUTED,
        (true, true, true) => BLUE,
        (true, true, false) => GREEN,
    };
    c.dot(r.x + 70.0, r.y + 10.5, 3.0, state);
    if b.discoverable {
        let w = c.measure(f, "visible", 9.0, true) + 8.0;
        c.rounded(Box2 { x: r.x + r.w - PAD - w, y: r.y + 4.0, w, h: 13.0 }, 4.0, PURPLE);
        c.text(f, r.x + r.w - PAD - w + 4.0, r.y + 5.5, "visible", 9.0, true, 0x000E14);
    }
    if !b.present || !b.powered {
        c.text(f, a.x, a.y, if b.present { "off" } else { "no adapter" }, 13.0, true, MUTED);
        return;
    }
    let x = a.x + c.text(f, a.x, a.y - 1.0, &b.alias, 13.0, true, TEXT);
    c.text_fit(f, x + 6.0, a.y + 1.0, &format!("{} paired", b.paired), 10.0, false, MUTED, a.x + a.w - x - 6.0);
    if b.connected.is_empty() {
        c.text(f, a.x, a.y + 18.0, "nothing connected", 10.0, false, MUTED);
        return;
    }
    for (i, d) in b.connected.iter().take(2).enumerate() {
        let y = a.y + 17.0 + i as f32 * 14.0;
        let batt = d.battery_pct.map(|p| format!("{p}%"));
        let bw = batt.as_deref().map(|t| c.measure(f, t, 10.0, true) + 4.0).unwrap_or(0.0);
        let more = if i == 1 && b.connected.len() > 2 { format!(" +{}", b.connected.len() - 2) } else { String::new() };
        c.text_fit(f, a.x, y, &format!("{}{more}", d.name), 11.0, false, TEXT, a.w - bw);
        if let (Some(t), Some(p)) = (batt, d.battery_pct) {
            let col = if p <= 20 { RED } else { GREEN };
            c.text(f, a.x + a.w - bw + 4.0, y + 1.0, &t, 10.0, true, col);
        }
    }
}

fn users(c: &mut Canvas, f: &mut Fonts, r: Box2, s: &Snapshot) {
    let a = frame(c, f, r, "USERS");
    let sessions: usize = s.users.iter().map(|u| u.sessions).sum();
    let mut summary = format!(
        "{} {} · {} {}",
        s.users.len(),
        if s.users.len() == 1 { "user" } else { "users" },
        sessions,
        if sessions == 1 { "session" } else { "sessions" }
    );
    if !s.links.is_empty() {
        summary += &format!(" · {} remote", s.links.len());
    }
    let sw = c.measure(f, &summary, 10.0, false);
    c.text(f, r.x + r.w - PAD - sw, r.y + 5.0, &summary, 10.0, false, MUTED);
    if s.users.is_empty() && s.links.is_empty() {
        c.text(f, a.x, a.y + 2.0, "nobody logged in", 12.0, false, MUTED);
        return;
    }
    let has_cmd: Vec<bool> = s.users.iter().map(|u| u.last_command.is_some()).collect();
    let plan = plan_rows(&has_cmd, s.links.len(), a.h + 4.0);
    let mut y = a.y;
    for (u, &cmd) in s.users.iter().zip(&plan.cmds) {
        user_row(c, f, a, y, u, s.now_unix, cmd);
        y += LINE + if cmd { CMD } else { 0.0 };
    }
    for l in s.links.iter().take(plan.links) {
        link_row(c, f, a, y, l);
        y += LINE;
    }
}

const LINE: f32 = 17.0;
const CMD: f32 = 14.0;

#[derive(Debug, PartialEq)]
struct Rows {
    users: usize,
    links: usize,
    /// Last command under each shown user.
    cmds: Vec<bool>,
}

/// What fits in `avail`, one line each, by priority: the most recently active user, the
/// remote links, the other users, then users' last commands with the room left. (The card's
/// header counts users, sessions and links, so nothing hidden goes unmentioned.)
fn plan_rows(has_cmd: &[bool], links: usize, avail: f32) -> Rows {
    let n = has_cmd.len();
    let fit = (avail / LINE).floor().max(1.0) as usize;
    let first = n.min(1);
    let shown_links = links.min(fit - first);
    let users = first + (n - first).min(fit - first - shown_links);
    let mut used = (users + shown_links) as f32 * LINE;
    let cmds = has_cmd[..users]
        .iter()
        .map(|&c| {
            let fits = c && used + CMD <= avail;
            if fits {
                used += CMD;
            }
            fits
        })
        .collect();
    Rows { users, links: shown_links, cmds }
}

/// A remote device: route marker, name, what it uses, route + round trip, what we send it.
///   ● omnibook   moonlight ssh   hotspot 4 ms    ↑1.2 MB/s
///   ○ fairphone6 vnc ssh         relay mad 52 ms
/// Filled dot = a direct path (hotspot, LAN, Tailscale peer-to-peer), hollow = relayed;
/// green/yellow/orange by round trip, so shape and colour both tell it.
fn link_row(c: &mut Canvas, f: &mut Fonts, a: Box2, y: f32, l: &Link) {
    let narrow = a.w < 360.0;
    let (c_how, c_route) =
        if narrow { (a.x + a.w * 0.29, a.x + a.w * 0.64) } else { (a.x + a.w * 0.27, a.x + a.w * 0.55) };
    let col = link_color(l);
    let (cx, cy) = (a.x + 3.5, y + 8.0);
    c.dot(cx, cy, 3.5, col);
    if matches!(l.route, Route::Relay(_) | Route::Unknown) {
        c.dot(cx, cy, 2.0, CARD); // hollow ring: relayed
    }
    c.text_fit(f, a.x + 11.0, y, &l.name, 12.0, true, TEXT, c_how - a.x - 17.0);
    let apps = if l.apps.is_empty() { "–".to_string() } else { l.apps.join(" ") };
    c.text_fit(f, c_how, y + 1.0, &apps, 11.0, false, PURPLE, c_route - c_how - 6.0);
    let route = match l.rtt_ms {
        Some(ms) if ms < 10.0 => format!("{} {ms:.1} ms", l.route.word()),
        Some(ms) => format!("{} {ms:.0} ms", l.route.word()),
        None => l.route.word(),
    };
    // The rate only on wide screens, and only while something flows.
    let rate = (!narrow && l.tx_bps >= 1_000.0).then(|| format!("↑{}", fmt::rate(l.tx_bps)));
    let rw = rate.as_deref().map(|t| c.measure(f, t, 11.0, false)).unwrap_or(0.0);
    c.text_fit(f, c_route, y + 1.0, &route, 11.0, false, col, a.x + a.w - c_route - rw - 6.0);
    if let Some(t) = rate {
        c.text(f, a.x + a.w - rw, y + 1.0, &t, 11.0, false, CYAN);
    }
}

/// Green: close (< 30 ms) on a direct path; yellow: relayed or 30-100 ms; orange: slower.
pub fn link_color(l: &Link) -> Rgb {
    let relayed = matches!(l.route, Route::Relay(_) | Route::Unknown);
    match l.rtt_ms {
        Some(ms) if ms >= 100.0 => ORANGE,
        Some(ms) if ms >= 30.0 => YELLOW,
        _ if relayed => YELLOW,
        _ => GREEN,
    }
}

fn user_row(c: &mut Canvas, f: &mut Fonts, a: Box2, y: f32, u: &User, now: u64, with_cmd: bool) {
    // Columns: name | how | since | last action (right-aligned).
    let narrow = a.w < 360.0; // portrait panel / phone: tighter columns, shorter words
    let (c_how, c_since) =
        if narrow { (a.x + a.w * 0.29, a.x + a.w * 0.64) } else { (a.x + a.w * 0.27, a.x + a.w * 0.55) };
    c.text_fit(f, a.x, y, &u.name, 12.0, true, BLUE, c_how - a.x - 6.0);
    let how =
        if u.sessions > u.kinds.len() { format!("{} ×{}", u.kinds.join(" "), u.sessions) } else { u.kinds.join(" ") };
    c.text_fit(f, c_how, y + 1.0, &how, 11.0, false, PURPLE, c_since - c_how - 6.0);
    let since = if now.saturating_sub(u.first_login) < 86_400 {
        format!("{}{}", if narrow { "" } else { "since " }, fmt::local_hm(u.first_login))
    } else {
        format!("for {}", fmt::span(now.saturating_sub(u.first_login)))
    };
    c.text(f, c_since, y + 1.0, &since, 11.0, false, TEXT);
    let idle = now.saturating_sub(u.last_active);
    let (act, col) = match idle {
        _ if u.locked => ("locked".to_string(), YELLOW),
        0..=9 => ("active now".to_string(), GREEN),
        _ if idle < 600 => (format!("{} ago", fmt::span(idle)), GREEN),
        _ => (format!("{} ago", fmt::span(idle)), MUTED),
    };
    let aw = c.measure(f, &act, 11.0, false);
    c.text(f, a.x + a.w - aw, y + 1.0, &act, 11.0, false, col);
    if let (true, Some(cmd)) = (with_cmd, &u.last_command) {
        let x = a.x + 8.0;
        let pw = c.text(f, x, y + 16.0, "›", 11.0, true, GREEN);
        c.text_fit(f, x + pw + 4.0, y + 16.0, cmd, 11.0, false, CYAN, a.x + a.w - x - pw - 4.0);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pairing_banner_draws_on_every_screen_shape() {
        let font = std::env::var("SOS_DASHBOARD_FONT").ok().and_then(|p| std::fs::read(p).ok());
        let bold = std::env::var("SOS_DASHBOARD_FONT_BOLD").ok().and_then(|p| std::fs::read(p).ok());
        let (Some(font), Some(bold)) = (font, bold) else { return }; // fonts: set by the Nix build
        let mut f = Fonts::load(&font, &bold).unwrap();
        let mut s = Snapshot::demo();
        s.pairing = Some(Pairing { name: "A very long phone name that must be cut".into(), code: "123456".into(), secs_left: 21 });
        for (w, h) in [(480, 320), (320, 480), (1116, 2484)] {
            let c = draw(&s, &mut f, w, h);
            assert!(c.ppm().len() > w * h);
        }
    }

    #[test]
    fn layout_fills_the_screen_without_overlaps() {
        // The panel landscape and portrait, and a phone (Fairphone 6: 1116x2484 at k≈3.5).
        for (w, h) in [(480.0, 320.0), (320.0, 480.0), (320.0, 712.0), (712.0, 320.0)] {
            check_layout(w, h);
        }
    }

    fn check_layout(w: f32, h: f32) {
        let boxes = layout(w, h);
        assert_eq!(boxes.len(), 9);
        for (wd, r) in &boxes {
            assert!(r.w > 20.0 && r.h > 20.0, "{wd:?} too small: {r:?}");
            assert!(r.x >= 0.0 && r.y >= 0.0 && r.x + r.w <= w + 0.01 && r.y + r.h <= h + 0.01, "{wd:?} off screen");
        }
        for (i, (wa, a)) in boxes.iter().enumerate() {
            for (wb, b) in boxes.iter().skip(i + 1) {
                let apart = a.x + a.w <= b.x + 0.01
                    || b.x + b.w <= a.x + 0.01
                    || a.y + a.h <= b.y + 0.01
                    || b.y + b.h <= a.y + 0.01;
                assert!(apart, "{wa:?} overlaps {wb:?}");
            }
        }
        let users = boxes.iter().find(|(w, _)| *w == Widget::Users).unwrap().1;
        assert!(users.y + users.h > h - 20.0, "users card should reach the bottom");
        assert!(users.h >= 60.0, "{w}x{h}: users card too small ({})", users.h);
    }

    #[test]
    fn user_rows_shed_commands_before_users() {
        let r = r3;
        // Room for everything: everyone, with commands.
        assert_eq!(plan_rows(&[true, true], 0, 100.0), r(2, 0, vec![true, true]));
        // Two one-liners fit (34) + one command (48): the most recent user keeps theirs.
        assert_eq!(plan_rows(&[true, true], 0, 50.0), r(2, 0, vec![true, false]));
        // Too many users: as many as fit, no commands.
        assert_eq!(plan_rows(&[true, true, true, true], 0, 40.0), r(2, 0, vec![false, false]));
        assert_eq!(plan_rows(&[false, true], 0, 48.0), r(2, 0, vec![false, true]));
        assert_eq!(plan_rows(&[], 0, 10.0), r(0, 0, vec![]));
    }

    #[test]
    fn links_come_before_other_users_and_commands() {
        // The landscape panel's users card (74): 1 user + 2 links + the command fit.
        assert_eq!(plan_rows(&[true], 2, 74.0), r3(1, 2, vec![true]));
        // A bit less room: the command goes, the links stay.
        assert_eq!(plan_rows(&[true], 2, 60.0), r3(1, 2, vec![false]));
        // The portrait panel's small card (2 lines): the active user and one link.
        assert_eq!(plan_rows(&[true, true], 2, 40.0), r3(1, 1, vec![false]));
        // Many links: the first user stays, links fill the rest.
        assert_eq!(plan_rows(&[true, true], 5, 74.0), r3(1, 3, vec![false]));
        // Links only (nobody logged in locally, someone streaming).
        assert_eq!(plan_rows(&[], 2, 74.0), r3(0, 2, vec![]));
    }

    fn r3(users: usize, links: usize, cmds: Vec<bool>) -> Rows {
        Rows { users, links, cmds }
    }

    #[test]
    fn link_colours() {
        let l = |route, rtt_ms| Link { route, rtt_ms, ..Default::default() };
        assert_eq!(link_color(&l(Route::Hotspot, Some(4.0))), GREEN);
        assert_eq!(link_color(&l(Route::Relay("mad".into()), Some(20.0))), YELLOW);
        assert_eq!(link_color(&l(Route::Direct, Some(45.0))), YELLOW);
        assert_eq!(link_color(&l(Route::Lan, Some(180.0))), ORANGE);
        assert_eq!(link_color(&l(Route::Lan, None)), GREEN);
    }

    #[test]
    fn levels() {
        assert_eq!(level(10.0), GREEN);
        assert_eq!(level(70.0), YELLOW);
        assert_eq!(level(90.0), RED);
    }
}
