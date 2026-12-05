//! A tiny software canvas: rectangles (rounded), anti-aliased text (fontdue), bars and a
//! sparkline, into a 0xRRGGBB buffer. Enough for a dashboard; no GPU, no toolkit.
//!
//! Callers draw in logical units (a 480x320 panel is 480x320); `k` scales them to pixels, so
//! the same layout is sharp on a phone-sized screen (glyphs are rasterised at the final size).

use std::collections::HashMap;

use fontdue::{Font, FontSettings, Metrics};

pub type Rgb = u32;

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Rect {
    pub x: f32,
    pub y: f32,
    pub w: f32,
    pub h: f32,
}

/// The two faces the dashboard uses.
pub struct Fonts {
    regular: Font,
    bold: Font,
    cache: HashMap<(bool, char, u32), (Metrics, Vec<u8>)>,
}

impl Fonts {
    pub fn load(regular: &[u8], bold: &[u8]) -> anyhow::Result<Fonts> {
        let f = |b: &[u8]| Font::from_bytes(b, FontSettings::default()).map_err(|e| anyhow::anyhow!("font: {e}"));
        Ok(Fonts { regular: f(regular)?, bold: f(bold)?, cache: HashMap::new() })
    }

    fn face(&self, bold: bool) -> &Font {
        if bold {
            &self.bold
        } else {
            &self.regular
        }
    }

    fn glyph(&mut self, bold: bool, ch: char, px: f32) -> &(Metrics, Vec<u8>) {
        let key = (bold, ch, px.to_bits());
        if !self.cache.contains_key(&key) {
            let g = self.face(bold).rasterize(ch, px);
            self.cache.insert(key, g);
        }
        &self.cache[&key]
    }

    /// Advance width of `text` at `px`.
    pub fn width(&mut self, text: &str, px: f32, bold: bool) -> f32 {
        text.chars().map(|c| self.glyph(bold, c, px).0.advance_width).sum()
    }

    /// Ascent above the baseline (to place text by its top edge).
    pub fn ascent(&self, px: f32, bold: bool) -> f32 {
        self.face(bold).horizontal_line_metrics(px).map(|m| m.ascent).unwrap_or(px * 0.8)
    }
}

pub struct Canvas {
    pub w: usize,
    pub h: usize,
    pub px: Vec<Rgb>,
    /// Pixels per logical unit.
    pub k: f32,
}

fn blend(dst: Rgb, src: Rgb, a: u32) -> Rgb {
    let ch = |s: u32| -> u32 {
        let d = (dst >> s) & 0xff;
        let c = (src >> s) & 0xff;
        ((c * a + d * (255 - a)) / 255) << s
    };
    ch(16) | ch(8) | ch(0)
}

impl Canvas {
    #[cfg(test)]
    pub fn new(w: usize, h: usize, bg: Rgb) -> Canvas {
        Canvas::scaled(w, h, bg, 1.0)
    }

    pub fn scaled(w: usize, h: usize, bg: Rgb, k: f32) -> Canvas {
        Canvas { w, h, px: vec![bg; w * h], k }
    }

    /// Logical size (what layouts work in).
    pub fn logical(&self) -> (f32, f32) {
        (self.w as f32 / self.k, self.h as f32 / self.k)
    }

    fn to_px(&self, r: Rect) -> Rect {
        Rect { x: r.x * self.k, y: r.y * self.k, w: r.w * self.k, h: r.h * self.k }
    }

    /// Advance width of `text` in logical units.
    pub fn measure(&self, f: &mut Fonts, text: &str, px: f32, bold: bool) -> f32 {
        f.width(text, px * self.k, bold) / self.k
    }

    fn put(&mut self, x: i32, y: i32, c: Rgb, a: u32) {
        if x >= 0 && y >= 0 && (x as usize) < self.w && (y as usize) < self.h && a > 0 {
            let i = y as usize * self.w + x as usize;
            self.px[i] = if a >= 255 { c } else { blend(self.px[i], c, a) };
        }
    }

    /// Filled rectangle with anti-aliased rounded corners.
    pub fn rounded(&mut self, r: Rect, radius: f32, c: Rgb) {
        let (r, radius) = (self.to_px(r), radius * self.k);
        let (x0, y0) = (r.x.floor() as i32, r.y.floor() as i32);
        let (x1, y1) = ((r.x + r.w).ceil() as i32, (r.y + r.h).ceil() as i32);
        let rad = radius.min(r.w / 2.0).min(r.h / 2.0).max(0.0);
        for y in y0..y1 {
            for x in x0..x1 {
                let (px, py) = (x as f32 + 0.5, y as f32 + 0.5);
                // Distance outside the rounded rectangle (signed-distance style coverage).
                let dx = (r.x + rad - px).max(px - (r.x + r.w - rad)).max(0.0);
                let dy = (r.y + rad - py).max(py - (r.y + r.h - rad)).max(0.0);
                let outside = (dx * dx + dy * dy).sqrt() - rad;
                let edge = (r.x - px).max(px - (r.x + r.w)).max((r.y - py).max(py - (r.y + r.h)));
                let d = if rad > 0.0 { outside } else { edge };
                let cov = (0.5 - d).clamp(0.0, 1.0);
                self.put(x, y, c, (cov * 255.0) as u32);
            }
        }
    }

    /// Text with its top-left at (x, y); returns the width drawn.
    #[allow(clippy::too_many_arguments)] // position, string, size, weight, colour: all needed
    pub fn text(&mut self, f: &mut Fonts, x: f32, y: f32, s: &str, px: f32, bold: bool, c: Rgb) -> f32 {
        let (x, y, px) = (x * self.k, y * self.k, px * self.k);
        let base = y + f.ascent(px, bold);
        let mut pen = x;
        for ch in s.chars() {
            let (m, bitmap) = f.glyph(bold, ch, px).clone();
            let gx = (pen + m.xmin as f32).round() as i32;
            let gy = (base - m.height as f32 - m.ymin as f32).round() as i32;
            for row in 0..m.height {
                for col in 0..m.width {
                    self.put(gx + col as i32, gy + row as i32, c, bitmap[row * m.width + col] as u32);
                }
            }
            pen += m.advance_width;
        }
        (pen - x) / self.k
    }

    /// Text clipped to `max_w`, with "…" when it doesn't fit.
    #[allow(clippy::too_many_arguments)]
    pub fn text_fit(&mut self, f: &mut Fonts, x: f32, y: f32, s: &str, px: f32, bold: bool, c: Rgb, max_w: f32) {
        if self.measure(f, s, px, bold) <= max_w {
            self.text(f, x, y, s, px, bold, c);
            return;
        }
        let mut t: String = s.into();
        while !t.is_empty() && self.measure(f, &format!("{t}…"), px, bold) > max_w {
            t.pop();
        }
        self.text(f, x, y, &format!("{}…", t.trim_end()), px, bold, c);
    }

    /// Horizontal gauge: track + filled part (0..=1).
    pub fn bar(&mut self, r: Rect, frac: f32, fg: Rgb, track: Rgb) {
        self.rounded(r, r.h / 2.0, track);
        let w = (r.w * frac.clamp(0.0, 1.0)).max(if frac > 0.0 { r.h } else { 0.0 });
        if w > 0.0 {
            self.rounded(Rect { w, ..r }, r.h / 2.0, fg);
        }
    }

    /// Chart of 0..=100 values, newest on the right: a filled area with a crisp top edge, or
    /// (`fill` false) just the edge, as a line.
    pub fn sparkline(&mut self, r: Rect, values: &[f32], fg: Rgb, fill: bool) {
        if values.is_empty() {
            return;
        }
        let r = self.to_px(r);
        let n = values.len().max(2) as f32;
        let step = r.w / (n - 1.0);
        for x in 0..r.w.ceil() as i32 {
            let fx = x as f32 / step;
            let i = fx.floor() as usize;
            let a = values.get(i).copied().unwrap_or(0.0);
            let b = values.get(i + 1).copied().unwrap_or(a);
            let v = (a + (b - a) * (fx - i as f32)).clamp(0.0, 100.0);
            let top = r.y + r.h * (1.0 - v / 100.0);
            let edge = self.k.max(1.0); // line thickness: 1 logical unit
            let end = if fill { (r.y + r.h).ceil() as i32 } else { (top + edge + 0.5).ceil() as i32 };
            for y in top.floor() as i32..end {
                let alpha = if y as f32 <= top + edge { 255 } else { 85 };
                self.put((r.x as i32) + x, y, fg, alpha);
            }
        }
    }

    /// Wi-Fi signal: four rising bars, `level` of them lit.
    pub fn signal(&mut self, x: f32, y: f32, h: f32, level: u8, on: Rgb, off: Rgb) {
        for i in 0..4u8 {
            let bh = h * (i as f32 + 1.0) / 4.0;
            let r = Rect { x: x + i as f32 * 4.0, y: y + h - bh, w: 3.0, h: bh };
            self.rounded(r, 1.0, if i < level { on } else { off });
        }
    }

    /// Small filled circle (status dot).
    pub fn dot(&mut self, cx: f32, cy: f32, rad: f32, c: Rgb) {
        self.rounded(Rect { x: cx - rad, y: cy - rad, w: rad * 2.0, h: rad * 2.0 }, rad, c);
    }

    /// Binary PPM (P6), for tests and the README screenshot.
    pub fn ppm(&self) -> Vec<u8> {
        let mut out = format!("P6\n{} {}\n255\n", self.w, self.h).into_bytes();
        for p in &self.px {
            out.extend_from_slice(&[(p >> 16) as u8, (p >> 8) as u8, *p as u8]);
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn blend_mixes_channels() {
        assert_eq!(blend(0x000000, 0xffffff, 255), 0xffffff);
        assert_eq!(blend(0x000000, 0xffffff, 0), 0x000000);
        assert_eq!(blend(0x000000, 0xff0000, 128), 0x800000);
    }

    #[test]
    fn rounded_rect_covers_inside_and_softens_corners() {
        let mut c = Canvas::new(20, 20, 0);
        c.rounded(Rect { x: 2.0, y: 2.0, w: 16.0, h: 16.0 }, 6.0, 0xffffff);
        assert_eq!(c.px[10 * 20 + 10], 0xffffff); // centre
        assert_eq!(c.px[0], 0); // outside
        assert_ne!(c.px[2 * 20 + 2], 0xffffff); // corner cut
    }

    #[test]
    fn bar_fills_proportionally() {
        let mut c = Canvas::new(100, 4, 0);
        c.bar(Rect { x: 0.0, y: 0.0, w: 100.0, h: 4.0 }, 0.5, 0x00ff00, 0x111111);
        assert_eq!(c.px[2 * 100 + 25], 0x00ff00);
        assert_eq!(c.px[2 * 100 + 75], 0x111111);
    }

    #[test]
    fn scaling_draws_the_same_shapes_bigger() {
        let mut c = Canvas::scaled(40, 40, 0, 2.0);
        assert_eq!(c.logical(), (20.0, 20.0));
        c.rounded(Rect { x: 10.0, y: 10.0, w: 10.0, h: 10.0 }, 0.0, 0xffffff);
        assert_eq!(c.px[19 * 40 + 19], 0); // logical (9.5, 9.5): outside
        assert_eq!(c.px[21 * 40 + 21], 0xffffff); // logical (10.5, 10.5): inside
        assert_eq!(c.px[39 * 40 + 39], 0xffffff);
    }

    #[test]
    fn ppm_header_and_size() {
        let c = Canvas::new(3, 2, 0x102030);
        let p = c.ppm();
        assert!(p.starts_with(b"P6\n3 2\n255\n"));
        assert_eq!(p.len(), "P6\n3 2\n255\n".len() + 3 * 2 * 3);
        assert_eq!(&p[p.len() - 3..], &[0x10, 0x20, 0x30]);
    }
}
