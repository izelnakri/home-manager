//! `--wayland`: the dashboard as a window (the Fairphone's "screen 1", next to Phosh).
//!
//! Battery first: samples are taken (every 2 s) only while the window has focus; Phosh shows one
//! app at a time, so an unfocused dashboard is hidden and costs nothing but its sleeping thread.
//! Drawn with the same software canvas as the SPI panel (no GPU), into a shared-memory buffer.

use std::num::NonZeroU32;
use std::rc::Rc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

use anyhow::{Context as _, Result};
use winit::application::ApplicationHandler;
use winit::event::WindowEvent;
use winit::event_loop::{ActiveEventLoop, EventLoop, EventLoopProxy};
use winit::platform::wayland::WindowAttributesExtWayland;
use winit::window::{Window, WindowId};

use crate::{collect, model, render, view};

struct App {
    fonts: render::Fonts,
    snap: Option<model::Snapshot>,
    window: Option<Rc<Window>>,
    surface: Option<softbuffer::Surface<Rc<Window>, Rc<Window>>>,
    focused: Arc<AtomicBool>,
}

impl App {
    fn redraw(&mut self) {
        let (Some(win), Some(surface), Some(snap)) = (&self.window, &mut self.surface, &self.snap) else { return };
        let size = win.inner_size();
        let (Some(w), Some(h)) = (NonZeroU32::new(size.width), NonZeroU32::new(size.height)) else { return };
        if surface.resize(w, h).is_err() {
            return;
        }
        let canvas = view::draw(snap, &mut self.fonts, w.get() as usize, h.get() as usize);
        if let Ok(mut buf) = surface.buffer_mut() {
            // Both are 0x00RRGGBB, one u32 per pixel.
            buf.copy_from_slice(&canvas.px);
            let _ = buf.present();
        }
    }
}

impl ApplicationHandler<model::Snapshot> for App {
    fn resumed(&mut self, el: &ActiveEventLoop) {
        if self.window.is_some() {
            return;
        }
        // app_id "sos-dashboard": what the swipe gestures (sos-swipe) look for.
        let attrs = Window::default_attributes().with_title("Dashboard").with_name("sos-dashboard", "sos-dashboard");
        let win = Rc::new(el.create_window(attrs).expect("a Wayland window"));
        let ctx = softbuffer::Context::new(win.clone()).expect("softbuffer context");
        self.surface = Some(softbuffer::Surface::new(&ctx, win.clone()).expect("softbuffer surface"));
        self.window = Some(win);
    }

    fn user_event(&mut self, _el: &ActiveEventLoop, snap: model::Snapshot) {
        self.snap = Some(snap);
        if let Some(w) = &self.window {
            w.request_redraw();
        }
    }

    fn window_event(&mut self, el: &ActiveEventLoop, _id: WindowId, ev: WindowEvent) {
        match ev {
            WindowEvent::CloseRequested => el.exit(),
            WindowEvent::Focused(f) => self.focused.store(f, Ordering::Relaxed),
            WindowEvent::Resized(_) => {
                if let Some(w) = &self.window {
                    w.request_redraw();
                }
            }
            WindowEvent::RedrawRequested => self.redraw(),
            _ => {}
        }
    }
}

/// The sampler on its own thread (tokio), feeding the window; it waits while the window is hidden.
fn sampler(name: String, demo: bool, focused: Arc<AtomicBool>, proxy: EventLoopProxy<model::Snapshot>) {
    let rt = tokio::runtime::Builder::new_current_thread().enable_all().build().expect("tokio runtime");
    rt.block_on(async move {
        let mut s = collect::Sampler::new(name).await;
        if !demo {
            s.sample().await; // primes the rate counters
            tokio::time::sleep(Duration::from_millis(500)).await;
        }
        let mut first = true;
        loop {
            if first || focused.load(Ordering::Relaxed) {
                let snap = if demo { model::Snapshot::demo() } else { s.sample().await };
                if proxy.send_event(snap).is_err() {
                    return; // the window closed
                }
                first = false;
                tokio::time::sleep(Duration::from_secs(2)).await;
            } else {
                tokio::time::sleep(Duration::from_millis(500)).await;
            }
        }
    });
}

pub fn run(fonts: render::Fonts, name: String, demo: bool) -> Result<()> {
    let el = EventLoop::<model::Snapshot>::with_user_event().build().context("no Wayland display ($WAYLAND_DISPLAY)")?;
    let focused = Arc::new(AtomicBool::new(true));
    let proxy = el.create_proxy();
    let f = focused.clone();
    std::thread::spawn(move || sampler(name, demo, f, proxy));
    let mut app = App { fonts, snap: None, window: None, surface: None, focused };
    el.run_app(&mut app).context("event loop")
}
