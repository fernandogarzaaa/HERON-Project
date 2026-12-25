//! HTTPS for a server bound beyond this computer, so a phone on the same network can reach Heron
//! without the token and every reply crossing the network readable.
//!
//! On a loopback address nothing changes: plain HTTP, as the Mac app and the web UI use it. On any
//! other address (`[server] bind`), Heron serves HTTPS, unless the owner turned on
//! `[server] allow_plain_http` for a network that encrypts by itself (a Tailscale address).
//!
//! The certificate is self-signed and made once, in `<home>/tls/`, unless the owner names their own
//! with `tls_cert` and `tls_key`. No certificate authority vouches for it, so the phone does not
//! trust it by name: Heron prints the certificate's SHA-256 fingerprint at startup, the owner types
//! it into the phone with the address, port and token, and the phone accepts only that certificate.

use anyhow::{bail, Context, Result};
use std::net::{IpAddr, SocketAddr};
use std::path::Path;
use std::sync::Arc;
use std::time::Duration;
use tokio::net::{TcpListener, TcpStream};
use tokio_rustls::rustls;
use tokio_rustls::server::TlsStream;
use tokio_rustls::TlsAcceptor;

/// A TLS handshake that takes longer than this is dropped.
const HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(10);
/// At most this many handshakes run at once; more connections wait to be accepted.
const MAX_HANDSHAKES: usize = 64;

/// HTTPS for one server: the acceptor and the certificate's fingerprint.
pub struct Tls {
    pub acceptor: TlsAcceptor,
    /// SHA-256 of the leaf certificate (DER), as uppercase hex pairs joined by `:`.
    pub fingerprint: String,
}

/// How a server bound to `ip` should talk. `None` is plain HTTP: always on loopback, and on another
/// address only with `allow_plain_http`.
pub fn prepare(server: &crate::config::ServerConfig, home: &Path, ip: IpAddr) -> Result<Option<Tls>> {
    if ip.to_canonical().is_loopback() {
        return Ok(None);
    }
    if server.allow_plain_http {
        eprintln!("Warning: Heron is serving plain HTTP on {ip}, because allow_plain_http is on. Anyone who can watch this network can read the token and every reply, unless the network encrypts by itself.");
        return Ok(None);
    }
    let (chain, key) = match (&server.tls_cert, &server.tls_key) {
        (Some(cert), Some(key)) => load_pem(cert, key)?,
        (None, None) => load_or_create(&home.join("tls"), ip)?,
        _ => bail!("Set both tls_cert and tls_key under [server], or neither (Heron then makes its own certificate)."),
    };
    let fingerprint = fingerprint(chain.first().context("the certificate file holds no certificate")?);
    #[allow(deprecated)] // ring's provider is the one this process already uses (as in src/mail.rs); the replacement is post-quantum
    let config = rustls::ServerConfig::builder_with_provider(Arc::new(rustls::crypto::ring::default_provider()))
        .with_safe_default_protocol_versions()?
        .with_no_client_auth()
        .with_single_cert(chain, key)
        .context("the TLS certificate and key don't work together")?;
    Ok(Some(Tls { acceptor: TlsAcceptor::from(Arc::new(config)), fingerprint }))
}

/// How the door for phones is served: always HTTPS, because a phone's key never crosses a network
/// readable, whatever `allow_plain_http` says for the owner's own bind.
pub fn prepare_for_phones(server: &crate::config::ServerConfig, home: &Path) -> Result<Tls> {
    let server = crate::config::ServerConfig { allow_plain_http: false, ..server.clone() };
    prepare(&server, home, std::net::Ipv4Addr::UNSPECIFIED.into())?.context("HTTPS is not available")
}

/// The fingerprint a phone has to find at the door.
pub fn phone_fingerprint(server: &crate::config::ServerConfig, home: &Path) -> Result<String> {
    prepare_for_phones(server, home).map(|t| t.fingerprint)
}

/// The line `heron serve` prints for pairing a phone.
pub fn pairing_line(fingerprint: &str) -> String {
    format!("HTTPS is on. To pair your phone, enter this certificate fingerprint (SHA-256) with the address, port and token:\n  {fingerprint}")
}

/// SHA-256 of a certificate, `AB:CD:…`.
pub fn fingerprint(cert: &rustls::pki_types::CertificateDer<'_>) -> String {
    use sha2::Digest;
    sha2::Sha256::digest(cert.as_ref()).iter().map(|b| format!("{b:02X}")).collect::<Vec<_>>().join(":")
}

type Chain = Vec<rustls::pki_types::CertificateDer<'static>>;
type Key = rustls::pki_types::PrivateKeyDer<'static>;

fn load_pem(cert: &Path, key: &Path) -> Result<(Chain, Key)> {
    use rustls::pki_types::pem::PemObject;
    let cert_pem = std::fs::read(cert).with_context(|| format!("couldn't read {}", cert.display()))?;
    let key_pem = std::fs::read(key).with_context(|| format!("couldn't read {}", key.display()))?;
    let chain = rustls::pki_types::CertificateDer::pem_slice_iter(&cert_pem)
        .collect::<std::result::Result<Vec<_>, _>>()
        .map_err(|e| anyhow::anyhow!("{} isn't a PEM certificate: {e:?}", cert.display()))?;
    if chain.is_empty() {
        bail!("{} holds no certificate", cert.display());
    }
    let key = rustls::pki_types::PrivateKeyDer::from_pem_slice(&key_pem).map_err(|e| anyhow::anyhow!("{} isn't a PEM private key: {e:?}", key.display()))?;
    Ok((chain, key))
}

/// The certificate in `dir`, made on first use. The key file is readable by the owner only.
fn load_or_create(dir: &Path, ip: IpAddr) -> Result<(Chain, Key)> {
    let (cert, key) = (dir.join("cert.pem"), dir.join("key.pem"));
    if cert.exists() && key.exists() {
        // Never replaced on its own: the phones that are paired know this certificate.
        return load_pem(&cert, &key).with_context(|| format!("Heron's certificate is damaged. Delete the folder {} for a new one, then pair your phones again", dir.display()));
    }
    // One without the other is a first start that was cut short: no phone has seen it, so begin again.
    for left in [&cert, &key] {
        if left.exists() {
            std::fs::remove_file(left).with_context(|| format!("couldn't replace {}", left.display()))?;
        }
    }
    std::fs::create_dir_all(dir).with_context(|| format!("couldn't create {}", dir.display()))?;
    let mut names = vec!["localhost".to_string(), "heron.local".to_string()];
    if !ip.is_unspecified() {
        names.push(ip.to_string());
    }
    let pair = rcgen::KeyPair::generate().context("couldn't make a key for the certificate")?;
    let mut params = rcgen::CertificateParams::new(names).context("couldn't describe the certificate")?;
    params.distinguished_name.push(rcgen::DnType::CommonName, "Heron on this computer");
    let made = params.self_signed(&pair).context("couldn't sign the certificate")?;
    // Each file appears whole or not at all, so a start cut short never leaves half of one.
    for (path, text) in [(&key, pair.serialize_pem()), (&cert, made.pem())] {
        let part = path.with_extension("part");
        let _ = std::fs::remove_file(&part);
        write_private(&part, text.as_bytes())?;
        std::fs::rename(&part, path).with_context(|| format!("couldn't write {}", path.display()))?;
    }
    load_pem(&cert, &key)
}

fn write_private(path: &Path, bytes: &[u8]) -> Result<()> {
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    use std::io::Write;
    let mut file = options.open(path).with_context(|| format!("couldn't create {}", path.display()))?;
    file.write_all(bytes)?;
    file.sync_all()?;
    Ok(())
}

/// A listener that hands axum only connections that finished the TLS handshake. Handshakes run off
/// to the side, at most [`MAX_HANDSHAKES`] at once, each cut off after [`HANDSHAKE_TIMEOUT`], so one
/// slow client never holds up the others.
pub struct TlsListener {
    ready: tokio::sync::mpsc::Receiver<(TlsStream<TcpStream>, SocketAddr)>,
    local: SocketAddr,
    accepting: tokio::task::JoinHandle<()>,
}

impl TlsListener {
    pub fn new(listener: TcpListener, acceptor: TlsAcceptor) -> std::io::Result<Self> {
        let local = listener.local_addr()?;
        let (tx, ready) = tokio::sync::mpsc::channel(MAX_HANDSHAKES);
        let slots = Arc::new(tokio::sync::Semaphore::new(MAX_HANDSHAKES));
        let accepting = tokio::spawn(async move {
            loop {
                let Ok(permit) = slots.clone().acquire_owned().await else { return };
                let (tcp, peer) = match listener.accept().await {
                    Ok(pair) => pair,
                    Err(_) => {
                        // Out of file descriptors and the like: wait a little, as axum's own listener does.
                        tokio::time::sleep(Duration::from_millis(50)).await;
                        continue;
                    }
                };
                let (acceptor, tx) = (acceptor.clone(), tx.clone());
                tokio::spawn(async move {
                    let _permit = permit;
                    if let Ok(Ok(tls)) = tokio::time::timeout(HANDSHAKE_TIMEOUT, acceptor.accept(tcp)).await {
                        let _ = tx.send((tls, peer)).await;
                    }
                });
            }
        });
        Ok(Self { ready, local, accepting })
    }
}

impl Drop for TlsListener {
    fn drop(&mut self) {
        self.accepting.abort();
    }
}

impl axum::serve::Listener for TlsListener {
    type Io = TlsStream<TcpStream>;
    type Addr = SocketAddr;

    async fn accept(&mut self) -> (Self::Io, Self::Addr) {
        match self.ready.recv().await {
            Some(pair) => pair,
            // The accepting task is gone (the runtime is shutting down): never hand out anything again.
            None => std::future::pending().await,
        }
    }

    fn local_addr(&self) -> std::io::Result<Self::Addr> {
        Ok(self.local)
    }
}

/// What axum is given: the TLS listener, tapped so the peer address reaches the handlers as
/// `ConnectInfo<SocketAddr>`, exactly as with a plain `TcpListener`.
pub type Served = axum::serve::TapIo<TlsListener, fn(&mut TlsStream<TcpStream>)>;

pub fn served(listener: TlsListener) -> Served {
    use axum::serve::ListenerExt;
    fn nothing(_: &mut TlsStream<TcpStream>) {}
    listener.tap_io(nothing as fn(&mut TlsStream<TcpStream>))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::config::ServerConfig;

    fn lan() -> IpAddr {
        "192.168.1.20".parse().unwrap()
    }

    #[test]
    fn loopback_stays_plain_and_any_other_address_is_https_unless_opted_out() {
        let dir = tempfile::tempdir().unwrap();
        let ip = |s: &str| s.parse::<IpAddr>().unwrap();
        let normal = ServerConfig::default();
        for local in ["127.0.0.1", "::1", "::ffff:127.0.0.1"] {
            assert!(prepare(&normal, dir.path(), ip(local)).unwrap().is_none(), "{local}");
        }
        let opted_out = ServerConfig { allow_plain_http: true, ..Default::default() };
        assert!(prepare(&opted_out, dir.path(), lan()).unwrap().is_none());
        assert!(!dir.path().join("tls").exists(), "no certificate is made until HTTPS is used");
        for beyond in ["192.168.1.20", "0.0.0.0", "::", "100.64.0.1"] {
            assert!(prepare(&normal, dir.path(), ip(beyond)).unwrap().is_some(), "{beyond}");
        }
    }

    #[test]
    fn a_half_made_certificate_is_made_again() {
        for left in ["key.pem", "cert.pem"] {
            let dir = tempfile::tempdir().unwrap();
            std::fs::create_dir_all(dir.path().join("tls")).unwrap();
            std::fs::write(dir.path().join("tls").join(left), "cut sho").unwrap();
            assert!(prepare(&ServerConfig::default(), dir.path(), lan()).unwrap().is_some(), "{left}");
        }
    }

    #[test]
    fn a_certificate_is_made_once_kept_private_and_reused() {
        let dir = tempfile::tempdir().unwrap();
        let tls = ServerConfig::default();
        let first = prepare(&tls, dir.path(), lan()).unwrap().expect("HTTPS");
        assert_eq!(first.fingerprint.len(), 32 * 3 - 1, "{}", first.fingerprint);
        assert!(first.fingerprint.chars().all(|c| c == ':' || c.is_ascii_hexdigit() && !c.is_ascii_lowercase()));
        let again = prepare(&tls, dir.path(), lan()).unwrap().unwrap();
        assert_eq!(again.fingerprint, first.fingerprint, "the same certificate is used next time, so the phone's pin keeps working");
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = std::fs::metadata(dir.path().join("tls/key.pem")).unwrap().permissions().mode();
            assert_eq!(mode & 0o077, 0, "the key is the owner's only");
        }
        // The owner's own pair works too, and naming only one of the two is an error.
        let own = ServerConfig { tls_cert: Some(dir.path().join("tls/cert.pem")), tls_key: Some(dir.path().join("tls/key.pem")), ..Default::default() };
        assert_eq!(prepare(&own, dir.path(), lan()).unwrap().unwrap().fingerprint, first.fingerprint);
        let half = ServerConfig { tls_cert: Some(dir.path().join("tls/cert.pem")), ..Default::default() };
        assert!(prepare(&half, dir.path(), lan()).is_err());
        assert!(pairing_line(&first.fingerprint).contains(&first.fingerprint));
    }

    #[tokio::test]
    async fn the_listener_serves_https_with_the_pinned_certificate() {
        let dir = tempfile::tempdir().unwrap();
        let tls = prepare(&ServerConfig::default(), dir.path(), lan()).unwrap().unwrap();
        let tcp = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = tcp.local_addr().unwrap();
        let app = axum::Router::new().route("/hello", axum::routing::get(|axum::extract::ConnectInfo(peer): axum::extract::ConnectInfo<SocketAddr>| async move { format!("hi {}", peer.ip()) }));
        let server = tokio::spawn(async move {
            axum::serve(served(TlsListener::new(tcp, tls.acceptor).unwrap()), app.into_make_service_with_connect_info::<SocketAddr>()).await
        });
        // A client that trusts exactly this certificate, the way the phone pins it.
        let pem = std::fs::read(dir.path().join("tls/cert.pem")).unwrap();
        let client = reqwest::Client::builder()
            .no_proxy()
            .add_root_certificate(reqwest::Certificate::from_pem(&pem).unwrap())
            .resolve("heron.local", addr)
            .build()
            .unwrap();
        let reply = client.get(format!("https://heron.local:{}/hello", addr.port())).send().await.unwrap();
        assert_eq!(reply.text().await.unwrap(), "hi 127.0.0.1", "the handler sees the peer address");
        // Plain HTTP to the same port gets no answer from the app.
        let plain = reqwest::Client::new().get(format!("http://127.0.0.1:{}/hello", addr.port())).timeout(Duration::from_secs(5)).send().await;
        assert!(plain.map(|r| !r.status().is_success()).unwrap_or(true));
        server.abort();
    }
}
