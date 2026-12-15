//! bt-access: reach the Pi from a phone over Bluetooth, with nothing configured on the Pi.
//!
//! The Pi is always visible. A phone pairs by showing a 6-digit code that the Pi shows too
//! (MHS screen, desktop notification): accept it on the Pi with SUPER+Y or `bt-accept`
//! (SIGUSR2). For a first pairing with nobody to accept, `bt-visible` (SIGUSR1, a logged-in user)
//! accepts without a code for a while (`--window`); `--boot-window` after boot too (off by
//! default: anyone nearby could pair then). A paired phone is trusted and can then,
//! at any time:
//!   * open a serial console and log in, no network needed (Serial Port Profile;
//!     e.g. "Serial Bluetooth Terminal" on Android);
//!   * join Bluetooth networking (PAN) and `mosh izelnakri@10.44.0.1` (e.g. from Termux);
//!   * act as a Bluetooth keyboard/mouse (HID; any "Bluetooth keyboard" app).

mod bluez;
mod policy;
mod pty;

use std::path::PathBuf;
use std::time::Duration;

use anyhow::{bail, Context as _};
use tokio::signal::unix::{signal, SignalKind};

#[derive(Debug, PartialEq)]
struct Args {
    name: String,
    window: Duration,
    boot_window: Duration,
    serial_channel: u16,
    login: String,
    nap_bridge: Option<String>,
    state_dir: PathBuf,
    prompt_cmd: Option<String>,
}

fn parse_args(mut it: impl Iterator<Item = String>) -> anyhow::Result<Args> {
    let mut a = Args {
        name: "izels-pi4".into(),
        window: Duration::from_secs(120),
        boot_window: Duration::ZERO,
        serial_channel: 22,
        login: "login".into(),
        nap_bridge: None,
        state_dir: "/run/bt-access".into(),
        prompt_cmd: None,
    };
    while let Some(flag) = it.next() {
        let mut value = || it.next().with_context(|| format!("{flag} needs a value"));
        match flag.as_str() {
            "--name" => a.name = value()?,
            "--window" => a.window = Duration::from_secs(value()?.parse().context("--window SECONDS")?),
            "--boot-window" => a.boot_window = Duration::from_secs(value()?.parse().context("--boot-window SECONDS")?),
            "--serial-channel" => a.serial_channel = value()?.parse().context("--serial-channel 1..30")?,
            "--login" => a.login = value()?,
            "--nap-bridge" => a.nap_bridge = Some(value()?),
            "--state-dir" => a.state_dir = value()?.into(),
            "--prompt-cmd" => a.prompt_cmd = Some(value()?),
            "-h" | "--help" => {
                println!("bt-access [--name N] [--window SECS] [--boot-window SECS] [--serial-channel C] [--login PATH] [--nap-bridge BR] [--state-dir DIR] [--prompt-cmd PATH]");
                std::process::exit(0);
            }
            other => bail!("unknown argument {other:?} (see --help)"),
        }
    }
    if !(1..=30).contains(&a.serial_channel) {
        bail!("--serial-channel must be 1..30 (RFCOMM)");
    }
    Ok(a)
}

#[tokio::main(flavor = "current_thread")]
async fn main() -> anyhow::Result<()> {
    let args = parse_args(std::env::args().skip(1))?;
    let conn = zbus::Connection::system().await.context("system D-Bus")?;

    let adapter = bluez::wait_for_adapter(&conn).await?;
    let window = bluez::WindowCell::open(args.boot_window);
    let prompts = bluez::Prompts::new(args.state_dir.clone(), args.prompt_cmd.clone());
    prompts.mark_window(window.is_open());
    bluez::register_agent(&conn, window.clone(), prompts.clone()).await?;
    bluez::open_adapter(&conn, &adapter, &args.name).await?;
    eprintln!(
        "{} visible as {:?}; pairing: accept on the Pi (SUPER+Y / bt-accept){}",
        adapter.as_str(),
        args.name,
        match args.boot_window.as_secs() {
            0 => String::new(),
            s => format!(", or without a code for {s}s"),
        }
    );

    bluez::register_serial_console(&conn, args.login.clone(), args.serial_channel).await?;
    eprintln!("serial console on RFCOMM channel {}", args.serial_channel);
    if let Some(br) = &args.nap_bridge {
        bluez::register_nap(&conn, &adapter, br).await?;
        eprintln!("Bluetooth network (NAP) on bridge {br}");
    }

    let mut reopen = signal(SignalKind::user_defined1())?;
    let mut accept = signal(SignalKind::user_defined2())?;
    let mut term = signal(SignalKind::terminate())?;
    let dbus = zbus::fdo::DBusProxy::new(&conn).await?;
    let bluez: zbus::names::BusName = "org.bluez".try_into()?;
    let mut tick = tokio::time::interval(Duration::from_secs(2));
    let mut was_open = window.is_open();
    loop {
        tokio::select! {
            _ = tick.tick() => {
                // bluetoothd restarted: our agent/profile/NAP registrations died with it. Exit so
                // systemd restarts us and we register again with the new daemon.
                if !dbus.name_has_owner(bluez.clone()).await.unwrap_or(false) {
                    bail!("bluetoothd went away; restarting to re-register");
                }
                if let Err(e) = bluez::trust_sweep(&conn, &window, &prompts).await {
                    eprintln!("trust sweep: {e:#}");
                }
                let open = window.is_open();
                if was_open && !open {
                    eprintln!("no-code window closed (pairing now needs an accept on the Pi; bt-visible reopens it)");
                }
                prompts.mark_window(open);
                was_open = open;
            }
            _ = reopen.recv() => {
                window.reopen(args.window);
                prompts.mark_window(true);
                match bluez::open_adapter(&conn, &adapter, &args.name).await {
                    Ok(()) => eprintln!("bt-visible: pairing without a code for {}s", args.window.as_secs()),
                    Err(e) => eprintln!("reopen: {e:#}"),
                }
            }
            _ = accept.recv() => match prompts.accept_pending() {
                Some(dev) => eprintln!("accepted on the Pi: {dev}"),
                None => eprintln!("bt-accept: no pairing request waiting"),
            },
            _ = term.recv() => {
                prompts.mark_window(false);
                return Ok(());
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn args(s: &str) -> anyhow::Result<Args> {
        parse_args(s.split_whitespace().map(String::from))
    }

    #[test]
    fn defaults() {
        let a = args("").unwrap();
        assert_eq!((a.name.as_str(), a.window.as_secs(), a.serial_channel, a.nap_bridge), ("izels-pi4", 120, 22, None));
        assert_eq!(a.state_dir, PathBuf::from("/run/bt-access"));
        assert_eq!(a.boot_window, Duration::ZERO, "nobody pairs without a code after boot");
    }

    #[test]
    fn all_flags() {
        let a = args("--name pi --window 60 --boot-window 30 --serial-channel 3 --login /bin/login --nap-bridge pan0 --state-dir /tmp/s --prompt-cmd /bin/true")
            .unwrap();
        assert_eq!(
            a,
            Args {
                name: "pi".into(),
                window: Duration::from_secs(60),
                boot_window: Duration::from_secs(30),
                serial_channel: 3,
                login: "/bin/login".into(),
                nap_bridge: Some("pan0".into()),
                state_dir: "/tmp/s".into(),
                prompt_cmd: Some("/bin/true".into()),
            }
        );
    }

    #[test]
    fn rejects_bad_input() {
        assert!(args("--window").is_err());
        assert!(args("--window soon").is_err());
        assert!(args("--serial-channel 31").is_err());
        assert!(args("--serial-channel 0").is_err());
        assert!(args("--frobnicate").is_err());
    }
}
