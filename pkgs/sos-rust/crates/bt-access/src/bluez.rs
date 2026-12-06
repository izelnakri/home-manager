//! BlueZ over D-Bus: the pairing agent, the serial-console profile, the PAN network server and
//! the adapter's visibility. Decisions are delegated to `policy`; this file only translates.

use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use anyhow::Context as _;
use zbus::fdo::ObjectManagerProxy;
use zbus::zvariant::{ObjectPath, OwnedObjectPath, OwnedValue, Value};
use zbus::{interface, Connection, Proxy};

use crate::policy::{decide, should_trust, Decision, DeviceState, Request, Window, ASK_TIMEOUT};

/// Pairing requests waiting for a human on the Pi, and the devices a human accepted.
/// `<state_dir>/pending` ("<code>\t<name>\t<deadline unix s>") is what the MHS dashboard shows;
/// `prompt_cmd <name> <code>` notifies the desktop. SIGUSR2 (`bt-accept`, SUPER+Y) accepts.
#[derive(Clone)]
pub struct Prompts {
    state: Arc<Mutex<PromptState>>,
    accepted: Arc<tokio::sync::Notify>,
    dir: PathBuf,
    prompt_cmd: Option<String>,
}

#[derive(Default)]
struct PromptState {
    pending: Option<String>,
    approved: HashSet<String>,
}

impl Prompts {
    pub fn new(dir: PathBuf, prompt_cmd: Option<String>) -> Self {
        let _ = std::fs::create_dir_all(&dir);
        let _ = std::fs::remove_file(dir.join("pending"));
        Self { state: Default::default(), accepted: Default::default(), dir, prompt_cmd }
    }

    pub fn is_approved(&self, device: &str) -> bool {
        self.state.lock().unwrap().approved.contains(device)
    }

    /// The human said yes (SIGUSR2): the waiting request goes through.
    pub fn accept_pending(&self) -> Option<String> {
        let mut s = self.state.lock().unwrap();
        let dev = s.pending.take()?;
        s.approved.insert(dev.clone());
        drop(s);
        self.accepted.notify_waiters();
        Some(dev)
    }

    /// Show the request, wait for an accept or the timeout.
    async fn ask(&self, device: &str, name: &str, code: Option<u32>) -> bool {
        let code = code.map(|c| format!("{c:06}")).unwrap_or_default();
        let deadline = SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0)
            + ASK_TIMEOUT.as_secs();
        self.state.lock().unwrap().pending = Some(device.to_string());
        let _ = std::fs::write(self.dir.join("pending"), format!("{code}\t{name}\t{deadline}\n"));
        eprintln!("agent: {name} wants to pair (code {code:?}): waiting {}s for bt-accept / SUPER+Y", ASK_TIMEOUT.as_secs());
        if let Some(cmd) = &self.prompt_cmd {
            let _ = tokio::process::Command::new(cmd).arg(name).arg(&code).spawn();
        }
        let wait = async {
            loop {
                let n = self.accepted.notified();
                if self.is_approved(device) {
                    return;
                }
                n.await;
            }
        };
        let ok = tokio::time::timeout(ASK_TIMEOUT, wait).await.is_ok();
        let mut s = self.state.lock().unwrap();
        if s.pending.as_deref() == Some(device) {
            s.pending = None;
        }
        drop(s);
        let _ = std::fs::remove_file(self.dir.join("pending"));
        ok
    }

    /// `<state_dir>/window` exists while the no-code window is open (bt-autopair reads it).
    pub fn mark_window(&self, open: bool) {
        let f = self.dir.join("window");
        if open {
            let _ = std::fs::write(f, "");
        } else {
            let _ = std::fs::remove_file(f);
        }
    }
}
use crate::pty::{bridge, spawn_on_pty, FdStream};

const BLUEZ: &str = "org.bluez";
pub const SERIAL_PORT_UUID: &str = "00001101-0000-1000-8000-00805f9b34fb";
const AGENT_PATH: &str = "/org/pi4/agent";
const SERIAL_PATH: &str = "/org/pi4/serial";

/// The pairing window, shared by the agent and the trust sweep.
#[derive(Clone)]
pub struct WindowCell(Arc<Mutex<Window>>);

impl WindowCell {
    pub fn open(length: Duration) -> Self {
        Self(Arc::new(Mutex::new(Window::open_at(Instant::now(), length))))
    }
    pub fn reopen(&self, length: Duration) {
        *self.0.lock().unwrap() = Window::open_at(Instant::now(), length);
    }
    pub fn is_open(&self) -> bool {
        self.0.lock().unwrap().is_open(Instant::now())
    }
}

#[derive(Debug, zbus::DBusError)]
#[zbus(prefix = "org.bluez.Error")]
pub enum AgentError {
    #[zbus(error)]
    ZBus(zbus::Error),
    Rejected(String),
}

async fn device_state(conn: &Connection, device: &ObjectPath<'_>) -> zbus::Result<DeviceState> {
    let p = Proxy::new(conn, BLUEZ, device.to_owned(), "org.bluez.Device1").await?;
    Ok(DeviceState {
        paired: p.get_property("Paired").await?,
        trusted: p.get_property("Trusted").await?,
        blocked: p.get_property("Blocked").await?,
    })
}

/// org.bluez.Agent1 with DisplayYesNo capability: a phone gets numeric comparison (both sides
/// show the same 6-digit code); the Pi's side is a human accepting it (Prompts), or the window.
pub struct Agent {
    pub window: WindowCell,
    pub prompts: Prompts,
}

impl Agent {
    async fn check(
        &self,
        conn: &Connection,
        device: &OwnedObjectPath,
        request: Request,
        code: Option<u32>,
    ) -> Result<(), AgentError> {
        let state = device_state(conn, device).await?;
        let approved = self.prompts.is_approved(device.as_str());
        let decision = match decide(request, self.window.is_open(), approved, state) {
            Decision::AskHuman => {
                let name = device_name(conn, device).await;
                if self.prompts.ask(device.as_str(), &name, code).await {
                    Decision::Accept
                } else {
                    Decision::Reject("not accepted on the Pi (SUPER+Y or bt-accept)")
                }
            }
            d => d,
        };
        match decision {
            Decision::Accept => {
                eprintln!("agent: {request:?} accepted for {}", device.as_str());
                Ok(())
            }
            Decision::Reject(why) => {
                eprintln!("agent: {request:?} rejected for {}: {why}", device.as_str());
                Err(AgentError::Rejected(why.into()))
            }
            Decision::AskHuman => unreachable!("resolved above"),
        }
    }
}

async fn device_name(conn: &Connection, device: &ObjectPath<'_>) -> String {
    match Proxy::new(conn, BLUEZ, device.to_owned(), "org.bluez.Device1").await {
        Ok(p) => p.get_property::<String>("Alias").await.unwrap_or_else(|_| device.to_string()),
        Err(_) => device.to_string(),
    }
}

#[interface(name = "org.bluez.Agent1")]
impl Agent {
    fn release(&self) {}

    async fn request_pin_code(
        &self,
        #[zbus(connection)] conn: &Connection,
        device: OwnedObjectPath,
    ) -> Result<String, AgentError> {
        self.check(conn, &device, Request::Pair, None).await?;
        Ok("0000".into()) // legacy (pre-2.1) devices only
    }

    fn display_pin_code(&self, _device: OwnedObjectPath, _pincode: String) {}

    async fn request_passkey(
        &self,
        #[zbus(connection)] conn: &Connection,
        device: OwnedObjectPath,
    ) -> Result<u32, AgentError> {
        self.check(conn, &device, Request::Pair, None).await?;
        Ok(0)
    }

    fn display_passkey(&self, _device: OwnedObjectPath, _passkey: u32, _entered: u16) {}

    async fn request_confirmation(
        &self,
        #[zbus(connection)] conn: &Connection,
        device: OwnedObjectPath,
        passkey: u32,
    ) -> Result<(), AgentError> {
        // Numeric comparison: the phone shows the same code.
        self.check(conn, &device, Request::Confirm, Some(passkey)).await
    }

    async fn request_authorization(
        &self,
        #[zbus(connection)] conn: &Connection,
        device: OwnedObjectPath,
    ) -> Result<(), AgentError> {
        // Just Works (a device that can't show a code): still a human's yes outside the window.
        self.check(conn, &device, Request::Confirm, None).await
    }

    async fn authorize_service(
        &self,
        #[zbus(connection)] conn: &Connection,
        device: OwnedObjectPath,
        _uuid: String,
    ) -> Result<(), AgentError> {
        self.check(conn, &device, Request::UseService, None).await
    }

    fn cancel(&self) {}
}

/// org.bluez.Profile1 for the Serial Port Profile: each connection gets its own `login`.
pub struct SerialConsole {
    pub login: String,
}

#[interface(name = "org.bluez.Profile1")]
impl SerialConsole {
    fn release(&self) {}

    async fn new_connection(
        &self,
        device: OwnedObjectPath,
        fd: zbus::zvariant::OwnedFd,
        _properties: HashMap<String, OwnedValue>,
    ) -> zbus::fdo::Result<()> {
        let fd: std::os::fd::OwnedFd = fd.into();
        let login = self.login.clone();
        let who = device.to_string();
        eprintln!("serial: console session for {who}");
        tokio::spawn(async move {
            let session = async {
                let (pty, child) = spawn_on_pty(&login, &[])?;
                bridge(FdStream::new(fd)?, pty, child).await
            };
            match session.await {
                Ok(()) => eprintln!("serial: session for {who} ended"),
                Err(e) => eprintln!("serial: session for {who} failed: {e:#}"),
            }
        });
        Ok(())
    }

    fn request_disconnection(&self, _device: OwnedObjectPath) {}
}

/// The first adapter (hci0 on the Pi), waiting for it: the UART controller appears a few
/// seconds after bluetoothd starts.
pub async fn wait_for_adapter(conn: &Connection) -> anyhow::Result<OwnedObjectPath> {
    let om = ObjectManagerProxy::builder(conn).destination(BLUEZ)?.path("/")?.build().await?;
    loop {
        if let Ok(objects) = om.get_managed_objects().await {
            let mut adapters: Vec<_> = objects
                .into_iter()
                .filter(|(_, ifaces)| ifaces.contains_key("org.bluez.Adapter1"))
                .map(|(p, _)| p)
                .collect();
            adapters.sort_by(|a, b| a.as_str().cmp(b.as_str()));
            if let Some(first) = adapters.into_iter().next() {
                return Ok(first);
            }
        }
        tokio::time::sleep(Duration::from_secs(1)).await;
    }
}

/// Power on, name it, and keep it visible + pairable (no timeout): pairing itself is gated by the
/// agent (a human's accept on the Pi, or the short window), so being findable is always safe.
pub async fn open_adapter(conn: &Connection, adapter: &OwnedObjectPath, name: &str) -> anyhow::Result<()> {
    let a = Proxy::new(conn, BLUEZ, adapter.clone(), "org.bluez.Adapter1").await?;
    // The controller (UART) takes a few seconds after the adapter appears: the first tries fail
    // with "Busy"/"Failed" (every start on the Pi; it used to exit and come back 3 s later).
    let mut tries = 0;
    while let Err(e) = a.set_property("Powered", true).await {
        tries += 1;
        if tries >= 20 {
            return Err(e).context("power on");
        }
        tokio::time::sleep(Duration::from_millis(500)).await;
    }
    a.set_property("Alias", name).await.context("set name")?;
    a.set_property("PairableTimeout", 0u32).await?;
    a.set_property("DiscoverableTimeout", 0u32).await?;
    a.set_property("Pairable", true).await?;
    a.set_property("Discoverable", true).await.context("make discoverable")?;
    Ok(())
}

pub async fn register_agent(conn: &Connection, window: WindowCell, prompts: Prompts) -> anyhow::Result<()> {
    conn.object_server().at(AGENT_PATH, Agent { window, prompts }).await?;
    let m = Proxy::new(conn, BLUEZ, "/org/bluez", "org.bluez.AgentManager1").await?;
    let path = ObjectPath::try_from(AGENT_PATH)?;
    m.call::<_, _, ()>("RegisterAgent", &(&path, "DisplayYesNo")).await.context("RegisterAgent")?;
    m.call::<_, _, ()>("RequestDefaultAgent", &(&path,)).await.context("RequestDefaultAgent")?;
    Ok(())
}

pub async fn register_serial_console(conn: &Connection, login: String, channel: u16) -> anyhow::Result<()> {
    conn.object_server().at(SERIAL_PATH, SerialConsole { login }).await?;
    let m = Proxy::new(conn, BLUEZ, "/org/bluez", "org.bluez.ProfileManager1").await?;
    let options: HashMap<&str, Value> = HashMap::from([
        ("Name", Value::from("izels-pi4 console")),
        ("Role", Value::from("server")),
        ("Channel", Value::from(channel)),
        ("RequireAuthentication", Value::from(true)), // paired (encrypted) links only
        ("RequireAuthorization", Value::from(true)),  // and the agent's say (trusted)
        ("AutoConnect", Value::from(false)),
    ]);
    let path = ObjectPath::try_from(SERIAL_PATH)?;
    m.call::<_, _, ()>("RegisterProfile", &(&path, SERIAL_PORT_UUID, options))
        .await
        .context("RegisterProfile (serial console)")?;
    Ok(())
}

/// Bluetooth networking: phones connecting to the "nap" service get a bnep interface that BlueZ
/// adds to `bridge` (which has the Pi's address and a DHCP server, see the NixOS module).
/// The registration lives as long as this D-Bus connection.
pub async fn register_nap(conn: &Connection, adapter: &OwnedObjectPath, bridge: &str) -> anyhow::Result<()> {
    let s = Proxy::new(conn, BLUEZ, adapter.clone(), "org.bluez.NetworkServer1").await?;
    s.call::<_, _, ()>("Register", &("nap", bridge)).await.context("NetworkServer1.Register(nap)")?;
    Ok(())
}

/// Devices that paired in the window or that a human accepted become trusted (they reconnect any
/// time later).
pub async fn trust_sweep(conn: &Connection, window: &WindowCell, prompts: &Prompts) -> anyhow::Result<()> {
    let om = ObjectManagerProxy::builder(conn).destination(BLUEZ)?.path("/")?.build().await?;
    for (path, ifaces) in om.get_managed_objects().await? {
        let Some(props) = ifaces.get("org.bluez.Device1") else { continue };
        let flag = |k: &str| props.get(k).and_then(|v| v.downcast_ref::<bool>().ok()).unwrap_or(false);
        let state = DeviceState { paired: flag("Paired"), trusted: flag("Trusted"), blocked: flag("Blocked") };
        if should_trust(window.is_open(), prompts.is_approved(path.as_str()), state) {
            let d = Proxy::new(conn, BLUEZ, path.clone(), "org.bluez.Device1").await?;
            d.set_property("Trusted", true).await?;
            let name = props.get("Alias").and_then(|v| v.downcast_ref::<String>().ok()).unwrap_or_default();
            eprintln!("trusted {name} ({})", path.as_str());
        }
    }
    Ok(())
}
