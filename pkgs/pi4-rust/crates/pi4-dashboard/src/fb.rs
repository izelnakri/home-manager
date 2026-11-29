//! Linux framebuffer output (/dev/fbN): finds the SPI panel, converts pixels to its format,
//! writes only the rows that changed (each write is pushed over SPI by fbtft), and keeps the
//! text console off it.

use std::fs::{self, File, OpenOptions};
use std::os::fd::AsRawFd;
use std::os::unix::fs::FileExt;
use std::path::{Path, PathBuf};

use anyhow::{bail, Context, Result};

use crate::render::Canvas;

/// Framebuffer names of SPI panels (fbtft names them after the driver).
pub const PANELS: &[&str] =
    &["fb_ili9486", "fb_ili9340", "fb_ili9341", "fb_ili9488", "fb_st7789v", "fb_st7735r", "fb_hx8357d"];

#[repr(C)]
#[derive(Default, Clone, Copy)]
struct Bitfield {
    offset: u32,
    length: u32,
    msb_right: u32,
}

#[repr(C)]
#[derive(Default)]
struct VarInfo {
    xres: u32,
    yres: u32,
    xres_virtual: u32,
    yres_virtual: u32,
    xoffset: u32,
    yoffset: u32,
    bits_per_pixel: u32,
    grayscale: u32,
    red: Bitfield,
    green: Bitfield,
    blue: Bitfield,
    transp: Bitfield,
    rest: [u32; 20], // nonstd .. reserved: not needed here
}

#[repr(C)]
struct FixInfo {
    id: [u8; 16],
    smem_start: libc::c_ulong,
    smem_len: u32,
    kind: u32,
    type_aux: u32,
    visual: u32,
    xpanstep: u16,
    ypanstep: u16,
    ywrapstep: u16,
    line_length: u32,
    mmio_start: libc::c_ulong,
    mmio_len: u32,
    accel: u32,
    capabilities: u16,
    reserved: [u16; 2],
}

#[repr(C)]
struct Con2Fb {
    console: u32,
    framebuffer: u32,
}

const FBIOGET_VSCREENINFO: libc::c_ulong = 0x4600;
const FBIOGET_FSCREENINFO: libc::c_ulong = 0x4602;
const FBIOGET_CON2FBMAP: libc::c_ulong = 0x460F;
const FBIOPUT_CON2FBMAP: libc::c_ulong = 0x4610;

/// The first framebuffer whose name is a known SPI panel: (/dev/fbN, N).
pub fn find_panel() -> Option<(PathBuf, u32)> {
    let mut found: Vec<(u32, String)> = fs::read_dir("/sys/class/graphics")
        .ok()?
        .flatten()
        .filter_map(|e| {
            let n = e.file_name().to_string_lossy().strip_prefix("fb")?.parse().ok()?;
            let name = fs::read_to_string(e.path().join("name")).ok()?;
            Some((n, name.trim().to_string()))
        })
        .filter(|(_, name)| PANELS.contains(&name.as_str()))
        .collect();
    found.sort();
    found.first().map(|(n, _)| (PathBuf::from(format!("/dev/fb{n}")), *n))
}

/// Pack one 0xRRGGBB pixel into the framebuffer's channel layout.
fn pack(rgb: u32, r: Bitfield, g: Bitfield, b: Bitfield) -> u32 {
    let ch = |v: u32, f: Bitfield| (v >> (8 - f.length.min(8))) << f.offset;
    ch((rgb >> 16) & 0xff, r) | ch((rgb >> 8) & 0xff, g) | ch(rgb & 0xff, b)
}

pub struct Framebuffer {
    file: File,
    pub index: Option<u32>,
    pub width: usize,
    pub height: usize,
    bytes_pp: usize,
    line_length: usize,
    var: VarInfo,
    last: Vec<u32>,
}

impl Framebuffer {
    pub fn open(path: &Path) -> Result<Framebuffer> {
        let file =
            OpenOptions::new().read(true).write(true).open(path).with_context(|| format!("{}", path.display()))?;
        let mut var = VarInfo::default();
        // SAFETY: FBIOGET_* fill structs whose layout matches <linux/fb.h>.
        let mut fix: FixInfo = unsafe { std::mem::zeroed() };
        unsafe {
            if libc::ioctl(file.as_raw_fd(), FBIOGET_VSCREENINFO, &mut var) != 0
                || libc::ioctl(file.as_raw_fd(), FBIOGET_FSCREENINFO, &mut fix) != 0
            {
                bail!("{}: not a framebuffer: {}", path.display(), std::io::Error::last_os_error());
            }
        }
        let bytes_pp = var.bits_per_pixel as usize / 8;
        if !(2..=4).contains(&bytes_pp) {
            bail!("{}: unsupported {} bits per pixel", path.display(), var.bits_per_pixel);
        }
        let index = path.file_name().and_then(|n| n.to_str()?.strip_prefix("fb")?.parse().ok());
        Ok(Framebuffer {
            file,
            index,
            width: var.xres as usize,
            height: var.yres as usize,
            bytes_pp,
            line_length: fix.line_length as usize,
            var,
            last: vec![],
        })
    }

    /// Move every text console that shows on this framebuffer to another one (the HDMI
    /// screen), so the console never draws over the dashboard. Returns how many moved.
    pub fn release_consoles(&self) -> usize {
        let Some(me) = self.index else { return 0 };
        let other = (0..32u32).find(|n| *n != me && Path::new(&format!("/sys/class/graphics/fb{n}")).exists());
        let Some(other) = other else { return 0 };
        let mut moved = 0;
        for console in 1..=63u32 {
            let mut m = Con2Fb { console, framebuffer: 0 };
            // SAFETY: plain struct in/out ioctls on our own fd.
            unsafe {
                if libc::ioctl(self.file.as_raw_fd(), FBIOGET_CON2FBMAP, &mut m) != 0 || m.framebuffer != me {
                    continue;
                }
                let mut put = Con2Fb { console, framebuffer: other };
                if libc::ioctl(self.file.as_raw_fd(), FBIOPUT_CON2FBMAP, &mut put) == 0 {
                    moved += 1;
                }
            }
        }
        moved
    }

    /// Write the canvas (top-left aligned); only rows that differ from the last frame.
    pub fn present(&mut self, c: &Canvas) -> Result<()> {
        let (w, h) = (c.w.min(self.width), c.h.min(self.height));
        let changed = |y: usize| -> bool {
            self.last.len() != c.px.len() || c.px[y * c.w..y * c.w + w] != self.last[y * c.w..y * c.w + w]
        };
        let Some(first) = (0..h).find(|&y| changed(y)) else { return Ok(()) };
        let last = (0..h).rev().find(|&y| changed(y)).unwrap_or(first);
        let mut buf = vec![0u8; (last - first + 1) * self.line_length];
        for y in first..=last {
            let row = &mut buf[(y - first) * self.line_length..];
            for x in 0..w {
                let v = pack(c.px[y * c.w + x], self.var.red, self.var.green, self.var.blue).to_le_bytes();
                row[x * self.bytes_pp..(x + 1) * self.bytes_pp].copy_from_slice(&v[..self.bytes_pp]);
            }
            if w < self.width {
                // Keep pixels right of the canvas as they are (don't blank a larger screen).
                let keep = &mut row[w * self.bytes_pp..self.line_length];
                self.file.read_exact_at(keep, (y * self.line_length + w * self.bytes_pp) as u64).ok();
            }
        }
        self.file.write_all_at(&buf, (first * self.line_length) as u64).context("framebuffer write")?;
        self.last = c.px.clone();
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn packs_rgb565_and_xrgb8888() {
        let bf = |offset, length| Bitfield { offset, length, msb_right: 0 };
        // RGB565: red 11/5, green 5/6, blue 0/5
        assert_eq!(pack(0xff0000, bf(11, 5), bf(5, 6), bf(0, 5)), 0xf800);
        assert_eq!(pack(0x00ff00, bf(11, 5), bf(5, 6), bf(0, 5)), 0x07e0);
        assert_eq!(pack(0x0000ff, bf(11, 5), bf(5, 6), bf(0, 5)), 0x001f);
        // XRGB8888
        assert_eq!(pack(0x123456, bf(16, 8), bf(8, 8), bf(0, 8)), 0x123456);
    }

    #[test]
    fn struct_sizes_match_linux_fb_h() {
        assert_eq!(std::mem::size_of::<VarInfo>(), 160);
        assert_eq!(std::mem::size_of::<FixInfo>(), if cfg!(target_pointer_width = "64") { 80 } else { 68 });
    }
}
