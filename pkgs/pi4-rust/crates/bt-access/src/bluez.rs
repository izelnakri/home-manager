//! BlueZ over D-Bus: the pairing agent, the serial-console profile, the PAN network server and
//! the adapter's visibility. Decisions are delegated to `policy`; this file only translates.

use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use anyhow::Context as _;
use zbus::fdo::ObjectManagerProxy;
use zbus::zvariant::{ObjectPath, OwnedObjectPath, OwnedValue, Value};
use zbus::{interface, Connection, Proxy};

use crate::policy::{decide, should_trust, Decision, DeviceState, Request, Window};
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

/// org.bluez.Agent1 with NoInputNoOutput capability: the phone shows "pair with izels-pi4?",
/// nothing has to be typed on the Pi.
pub struct Agent {
    pub window: WindowCell,
}

impl Agent {
    async fn check(&self, conn: &Connection, device: &OwnedObjectPath, request: Request) -> Result<(), AgentError> {
        let state = device_state(conn, device).await?;
        match decide(request, self.window.is_open(), state) {
            Decision::Accept => {
                eprintln!("agent: {request:?} accepted for {}", device.as_str());
                Ok(())
            }
            Decision::Reject(why) => {
                eprintln!("agent: {request:?} rejected for {}: {why}", device.as_str());
                Err(AgentError::Rejected(why.into()))
            }
        }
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
        self.check(conn, &device, Request::Pair).await?;
        Ok("0000".into()) // legacy (pre-2.1) devices only
    }

    fn display_pin_code(&self, _device: OwnedObjectPath, _pincode: String) {}

    async fn request_passkey(
        &self,
        #[zbus(connection)] conn: &Connection,
        device: OwnedObjectPath,
    ) -> Result<u32, AgentError> {
        self.check(conn, &device, Request::Pair).await?;
        Ok(0)
    }

    fn display_passkey(&self, _device: OwnedObjectPath, _passkey: u32, _entered: u16) {}

    async fn request_confirmation(
        &self,
        #[zbus(connection)] conn: &Connection,
        device: OwnedObjectPath,
        _passkey: u32,
    ) -> Result<(), AgentError> {
        self.check(conn, &device, Request::Pair).await
    }

    async fn request_authorization(
        &self,
        #[zbus(connection)] conn: &Connection,
        device: OwnedObjectPath,
    ) -> Result<(), AgentError> {
        self.check(conn, &device, Request::Pair).await
    }

    async fn authorize_service(
        &self,
        #[zbus(connection)] conn: &Connection,
        device: OwnedObjectPath,
        _uuid: String,
    ) -> Result<(), AgentError> {
        self.check(conn, &device, Request::UseService).await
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

/// Power on, name it, and make it visible + pairable for `window` (BlueZ closes both itself).
pub async fn open_adapter(
    conn: &Connection,
    adapter: &OwnedObjectPath,
    name: &str,
    window: Duration,
) -> anyhow::Result<()> {
    let a = Proxy::new(conn, BLUEZ, adapter.clone(), "org.bluez.Adapter1").await?;
    let secs = u32::try_from(window.as_secs()).unwrap_or(u32::MAX);
    a.set_property("Powered", true).await.context("power on")?;
    a.set_property("Alias", name).await.context("set name")?;
    a.set_property("PairableTimeout", secs).await?;
    a.set_property("DiscoverableTimeout", secs).await?;
    a.set_property("Pairable", true).await?;
    a.set_property("Discoverable", true).await.context("make discoverable")?;
    Ok(())
}

pub async fn register_agent(conn: &Connection, window: WindowCell) -> anyhow::Result<()> {
    conn.object_server().at(AGENT_PATH, Agent { window }).await?;
    let m = Proxy::new(conn, BLUEZ, "/org/bluez", "org.bluez.AgentManager1").await?;
    let path = ObjectPath::try_from(AGENT_PATH)?;
    m.call::<_, _, ()>("RegisterAgent", &(&path, "NoInputNoOutput")).await.context("RegisterAgent")?;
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

/// Devices that pair during the window become trusted (they reconnect later without the window).
pub async fn trust_sweep(conn: &Connection, window: &WindowCell) -> anyhow::Result<()> {
    if !window.is_open() {
        return Ok(());
    }
    let om = ObjectManagerProxy::builder(conn).destination(BLUEZ)?.path("/")?.build().await?;
    for (path, ifaces) in om.get_managed_objects().await? {
        let Some(props) = ifaces.get("org.bluez.Device1") else { continue };
        let flag = |k: &str| props.get(k).and_then(|v| v.downcast_ref::<bool>().ok()).unwrap_or(false);
        let state = DeviceState { paired: flag("Paired"), trusted: flag("Trusted"), blocked: flag("Blocked") };
        if should_trust(window.is_open(), state) {
            let d = Proxy::new(conn, BLUEZ, path.clone(), "org.bluez.Device1").await?;
            d.set_property("Trusted", true).await?;
            let name = props.get("Alias").and_then(|v| v.downcast_ref::<String>().ok()).unwrap_or_default();
            eprintln!("trusted {name} ({})", path.as_str());
        }
    }
    Ok(())
}
