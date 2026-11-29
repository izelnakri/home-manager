//! A login session on a pseudo-terminal, bridged to a byte stream (the Bluetooth serial socket).
//! Like a serial getty, but the "serial line" is an RFCOMM socket handed over by BlueZ.

use std::io;
use std::os::fd::{AsFd, AsRawFd, OwnedFd};
use std::pin::Pin;
use std::process::Stdio;
use std::task::{ready, Context, Poll};

use anyhow::Context as _;
use nix::fcntl::{fcntl, FcntlArg, OFlag};
use nix::pty::openpty;
use tokio::io::unix::AsyncFd;
use tokio::io::{AsyncRead, AsyncWrite, ReadBuf};
use tokio::process::{Child, Command};

/// Non-blocking async read/write over any stream-like fd (socket, pty master).
pub struct FdStream(AsyncFd<OwnedFd>);

impl FdStream {
    pub fn new(fd: OwnedFd) -> io::Result<Self> {
        let flags = OFlag::from_bits_truncate(fcntl(fd.as_raw_fd(), FcntlArg::F_GETFL)?);
        fcntl(fd.as_raw_fd(), FcntlArg::F_SETFL(flags | OFlag::O_NONBLOCK))?;
        // SAFETY: OwnedFd is a valid open fd, owned (and so kept open) by the AsyncFd until drop,
        // and as_raw_fd() always returns that same fd.
        let fd = unsafe { AsyncFd::register(fd) }.map_err(io::Error::from)?;
        Ok(Self(fd))
    }
}

impl AsyncRead for FdStream {
    fn poll_read(self: Pin<&mut Self>, cx: &mut Context<'_>, buf: &mut ReadBuf<'_>) -> Poll<io::Result<()>> {
        loop {
            let mut guard = ready!(self.0.poll_read_ready(cx))?;
            let unfilled = buf.initialize_unfilled();
            match guard.try_io(|fd| nix::unistd::read(fd.as_raw_fd(), unfilled).map_err(io::Error::from)) {
                Ok(Ok(n)) => {
                    buf.advance(n);
                    return Poll::Ready(Ok(()));
                }
                // A pty master reads EIO once the last slave fd closes (the shell exited): EOF.
                Ok(Err(e)) if e.raw_os_error() == Some(libc::EIO) => return Poll::Ready(Ok(())),
                Ok(Err(e)) => return Poll::Ready(Err(e)),
                Err(_would_block) => continue,
            }
        }
    }
}

impl AsyncWrite for FdStream {
    fn poll_write(self: Pin<&mut Self>, cx: &mut Context<'_>, data: &[u8]) -> Poll<io::Result<usize>> {
        loop {
            let mut guard = ready!(self.0.poll_write_ready(cx))?;
            match guard.try_io(|fd| nix::unistd::write(fd.get_ref().as_fd(), data).map_err(io::Error::from)) {
                Ok(result) => return Poll::Ready(result),
                Err(_would_block) => continue,
            }
        }
    }
    fn poll_flush(self: Pin<&mut Self>, _: &mut Context<'_>) -> Poll<io::Result<()>> {
        Poll::Ready(Ok(()))
    }
    fn poll_shutdown(self: Pin<&mut Self>, _: &mut Context<'_>) -> Poll<io::Result<()>> {
        Poll::Ready(Ok(()))
    }
}

/// Starts `program args` as the leader of a new session whose controlling terminal is a fresh
/// pty (what `login`/a shell expect). Returns the pty master and the child.
pub fn spawn_on_pty(program: &str, args: &[&str]) -> anyhow::Result<(FdStream, Child)> {
    let pty = openpty(None, None).context("openpty")?;
    let slave = pty.slave;
    let mut cmd = Command::new(program);
    cmd.args(args)
        .env_clear()
        // Phone serial apps (Serial Bluetooth Terminal & co.) show text, they don't emulate a
        // terminal: "dumb" keeps the shell's line editor and programs from sending cursor and
        // colour escapes (zsh drops to plain line input). A real terminal: SSH over Bluetooth.
        .env("TERM", "dumb")
        .env("PATH", std::env::var_os("PATH").unwrap_or_else(|| "/run/wrappers/bin:/run/current-system/sw/bin".into()))
        .stdin(Stdio::from(slave.try_clone()?))
        .stdout(Stdio::from(slave.try_clone()?))
        .stderr(Stdio::from(slave))
        .kill_on_drop(true);
    // SAFETY: only async-signal-safe calls between fork and exec.
    unsafe {
        cmd.pre_exec(|| {
            if libc::setsid() < 0 || libc::ioctl(0, libc::TIOCSCTTY as _, 0) < 0 {
                return Err(io::Error::last_os_error());
            }
            Ok(())
        });
    }
    let child = cmd.spawn().with_context(|| format!("spawn {program}"))?;
    Ok((FdStream::new(pty.master)?, child))
}

/// Pumps bytes both ways until either side closes or the session ends, then hangs up the
/// session (the child gets SIGHUP like on a real line drop, then is killed).
pub async fn bridge(remote: FdStream, pty: FdStream, mut child: Child) -> anyhow::Result<()> {
    let (mut remote_rx, mut remote_tx) = tokio::io::split(remote);
    let (mut pty_rx, mut pty_tx) = tokio::io::split(pty);
    // The phone hanging up (EOF, or a reset on Bluetooth links) is a normal end of session.
    let hung_up = |r: std::io::Result<u64>| match r {
        Err(e) if matches!(e.kind(), io::ErrorKind::ConnectionReset | io::ErrorKind::BrokenPipe) => Ok(0),
        other => other,
    };
    tokio::select! {
        r = tokio::io::copy(&mut remote_rx, &mut pty_tx) => { hung_up(r).context("remote -> pty")?; }
        r = tokio::io::copy(&mut pty_rx, &mut remote_tx) => { hung_up(r).context("pty -> remote")?; }
        _ = child.wait() => {}
    }
    if let Some(pid) = child.id() {
        // Negative pid: the whole session/process group (login and the shell it started).
        let _ = nix::sys::signal::kill(nix::unistd::Pid::from_raw(-(pid as i32)), nix::sys::signal::Signal::SIGHUP);
    }
    let _ = child.kill().await;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::net::UnixStream;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    /// One end of a socketpair stands in for the phone, the other for BlueZ's RFCOMM fd.
    fn socket_pair() -> (FdStream, UnixStream) {
        let (ours, phone) = UnixStream::pair().unwrap();
        (FdStream::new(OwnedFd::from(ours)).unwrap(), phone)
    }

    async fn read_until(phone: &mut tokio::net::UnixStream, needle: &str) -> String {
        let mut seen = String::new();
        let mut buf = [0u8; 256];
        while !seen.contains(needle) {
            let n = tokio::time::timeout(std::time::Duration::from_secs(10), phone.read(&mut buf))
                .await
                .expect("timed out waiting for output")
                .unwrap();
            assert!(n > 0, "stream closed before {needle:?}; got {seen:?}");
            seen.push_str(&String::from_utf8_lossy(&buf[..n]));
        }
        seen
    }

    #[tokio::test]
    async fn session_has_a_controlling_tty_and_echoes_through_the_bridge() {
        let (remote, phone) = socket_pair();
        let (pty, child) =
            spawn_on_pty("/bin/sh", &["-c", "tty -s && echo has-tty; read line; echo got:$line"]).unwrap();
        let session = tokio::spawn(bridge(remote, pty, child));
        phone.set_nonblocking(true).unwrap();
        let mut phone = tokio::net::UnixStream::from_std(phone).unwrap();
        read_until(&mut phone, "has-tty").await;
        phone.write_all(b"hello\r").await.unwrap();
        read_until(&mut phone, "got:hello").await;
        tokio::time::timeout(std::time::Duration::from_secs(10), session).await.unwrap().unwrap().unwrap();
    }

    #[tokio::test]
    async fn phone_hanging_up_ends_the_session() {
        let (remote, phone) = socket_pair();
        let (pty, child) = spawn_on_pty("/bin/sh", &["-c", "sleep 60"]).unwrap();
        let session = tokio::spawn(bridge(remote, pty, child));
        drop(phone); // line drop
        tokio::time::timeout(std::time::Duration::from_secs(10), session).await.unwrap().unwrap().unwrap();
    }
}
