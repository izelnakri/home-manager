//! bt-access: reach a headless Pi from a phone over Bluetooth, with nothing configured on the Pi.
//!
//! After boot the Pi is visible and pairable for a few minutes (`--window`). Pair from the
//! phone; it becomes trusted and from then on can, at any time:
//!   * open a serial console and log in, no network needed (Serial Port Profile;
//!     e.g. "Serial Bluetooth Terminal" on Android);
//!   * join Bluetooth networking (PAN) and `ssh izelnakri@10.44.0.1` (e.g. from Termux);
//!   * act as a Bluetooth keyboard/mouse (HID; any "Bluetooth keyboard" app).
//!
//! `bt-visible` (SIGUSR1) reopens the window for another phone.

mod bluez;
mod policy;
mod pty;

use std::time::Duration;

use anyhow::{bail, Context as _};
use tokio::signal::unix::{signal, SignalKind};

#[derive(Debug, PartialEq)]
struct Args {
    name: String,
    window: Duration,
    serial_channel: u16,
    login: String,
    nap_bridge: Option<String>,
}

fn parse_args(mut it: impl Iterator<Item = String>) -> anyhow::Result<Args> {
    let mut a = Args {
        name: "izels-pi4".into(),
        window: Duration::from_secs(300),
        serial_channel: 22,
        login: "login".into(),
        nap_bridge: None,
    };
    while let Some(flag) = it.next() {
        let mut value = || it.next().with_context(|| format!("{flag} needs a value"));
        match flag.as_str() {
            "--name" => a.name = value()?,
            "--window" => a.window = Duration::from_secs(value()?.parse().context("--window SECONDS")?),
            "--serial-channel" => a.serial_channel = value()?.parse().context("--serial-channel 1..30")?,
            "--login" => a.login = value()?,
            "--nap-bridge" => a.nap_bridge = Some(value()?),
            "-h" | "--help" => {
                println!("bt-access [--name N] [--window SECS] [--serial-channel C] [--login PATH] [--nap-bridge BR]");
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
    let window = bluez::WindowCell::open(args.window);
    bluez::register_agent(&conn, window.clone()).await?;
    bluez::open_adapter(&conn, &adapter, &args.name, args.window).await?;
    eprintln!("{} visible + pairable as {:?} for {}s", adapter.as_str(), args.name, args.window.as_secs());

    bluez::register_serial_console(&conn, args.login.clone(), args.serial_channel).await?;
    eprintln!("serial console on RFCOMM channel {}", args.serial_channel);
    if let Some(br) = &args.nap_bridge {
        bluez::register_nap(&conn, &adapter, br).await?;
        eprintln!("Bluetooth network (NAP) on bridge {br}");
    }

    let mut reopen = signal(SignalKind::user_defined1())?;
    let mut term = signal(SignalKind::terminate())?;
    let dbus = zbus::fdo::DBusProxy::new(&conn).await?;
    let bluez: zbus::names::BusName = "org.bluez".try_into()?;
    let mut tick = tokio::time::interval(Duration::from_secs(2));
    let mut was_open = true;
    loop {
        tokio::select! {
            _ = tick.tick() => {
                // bluetoothd restarted: our agent/profile/NAP registrations died with it. Exit so
                // systemd restarts us and we register again with the new daemon.
                if !dbus.name_has_owner(bluez.clone()).await.unwrap_or(false) {
                    bail!("bluetoothd went away; restarting to re-register");
                }
                if let Err(e) = bluez::trust_sweep(&conn, &window).await {
                    eprintln!("trust sweep: {e:#}");
                }
                let open = window.is_open();
                if was_open && !open {
                    eprintln!("pairing window closed (trusted devices still connect; bt-visible reopens it)");
                }
                was_open = open;
            }
            _ = reopen.recv() => {
                window.reopen(args.window);
                match bluez::open_adapter(&conn, &adapter, &args.name, args.window).await {
                    Ok(()) => eprintln!("visible + pairable again for {}s", args.window.as_secs()),
                    Err(e) => eprintln!("reopen: {e:#}"),
                }
            }
            _ = term.recv() => return Ok(()),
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
        assert_eq!((a.name.as_str(), a.window.as_secs(), a.serial_channel, a.nap_bridge), ("izels-pi4", 300, 22, None));
    }

    #[test]
    fn all_flags() {
        let a = args("--name pi --window 60 --serial-channel 3 --login /bin/login --nap-bridge pan0").unwrap();
        assert_eq!(
            a,
            Args {
                name: "pi".into(),
                window: Duration::from_secs(60),
                serial_channel: 3,
                login: "/bin/login".into(),
                nap_bridge: Some("pan0".into()),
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
