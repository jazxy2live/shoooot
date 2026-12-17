//! Carries Shoooot's own conversation between a phone and a computer that aren't on the same
//! network. Both ends look like an ordinary local connection to the app: the phone calls a port on
//! itself, and the computer gets a call on the port it already answers for Wi-Fi.
//!
//! iroh finds the computer by a public key that comes from the pair key, connects the two directly
//! if their networks allow it, and goes through a public relay if not. What passes is encrypted
//! twice: by iroh, and by Shoooot itself before it gets here.

use iroh::{
    Endpoint, EndpointAddr, RelayProtocolVersion, SecretKey,
    address_lookup::{DnsAddressLookup, PkarrResolver},
    endpoint::{Connection, Incoming, QuicTransportConfig, VarInt, presets},
};
use std::{
    io,
    net::Ipv4Addr,
    sync::{Arc, OnceLock},
    time::Duration,
};
use tokio::{
    net::{TcpListener, TcpStream},
    runtime::Runtime,
    sync::Semaphore,
    time::timeout,
};

#[cfg(any(target_os = "android", feature = "jni"))]
mod android;
mod ffi;

const PROTOCOL: &[u8] = b"shoooot/1";
/// Phones and strangers together. A stranger is gone within seconds.
const MAX_CALLERS: usize = 16;
const MAX_LINES_EACH: u32 = 12;

type Result<T> = std::result::Result<T, Box<dyn std::error::Error + Send + Sync>>;
/// Sent first on every line. Only someone who scanned the code can work it out.
pub type Pass = [u8; 32];

fn runtime() -> &'static Runtime {
    static RUNTIME: OnceLock<Runtime> = OnceLock::new();
    RUNTIME.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .thread_name("shoooot-far")
            .enable_all()
            .build()
            .expect("the system can start threads")
    })
}

fn transport() -> QuicTransportConfig {
    QuicTransportConfig::builder()
        // Notices a lost network, and keeps the way through routers open in between.
        .keep_alive_interval(Duration::from_secs(15))
        .max_idle_timeout(Some(Duration::from_secs(40).try_into().expect("is in range")))
        .max_concurrent_bidi_streams(VarInt::from_u32(MAX_LINES_EACH))
        .max_concurrent_uni_streams(VarInt::from_u32(0))
        .build()
}

/// The computer's end.
pub struct Answering {
    endpoint: Endpoint,
}

impl Answering {
    /// Passes calls from paired phones to `port` on this computer.
    pub fn start(secret: [u8; 32], pass: Pass, port: u16) -> Result<Self> {
        runtime().block_on(async {
            let endpoint = Endpoint::builder(presets::N0)
                .secret_key(SecretKey::from_bytes(&secret))
                .min_relay_protocol_version(RelayProtocolVersion::V3)
                .transport_config(transport())
                .alpns(vec![PROTOCOL.to_vec()])
                .bind()
                .await?;
            let calls = endpoint.clone();
            tokio::spawn(async move {
                let room = Arc::new(Semaphore::new(MAX_CALLERS));
                while let Some(call) = calls.accept().await {
                    let Ok(place) = room.clone().try_acquire_owned() else {
                        call.refuse();
                        continue;
                    };
                    tokio::spawn(async move {
                        let _ = answer(call, pass, port).await;
                        drop(place);
                    });
                }
            });
            Ok(Self { endpoint })
        })
    }

    /// Whether it has reached the internet, so that phones can find it.
    pub fn is_reachable(&self, within: Duration) -> bool {
        runtime().block_on(async { timeout(within, self.endpoint.online()).await.is_ok() })
    }

    pub fn stop(&self) {
        let _ = runtime().block_on(async { timeout(Duration::from_secs(3), self.endpoint.close()).await });
    }
}

async fn answer(call: Incoming, pass: Pass, port: u16) -> Result<()> {
    let caller = timeout(Duration::from_secs(15), call.accept()?).await??;
    let mut is_known = false;
    loop {
        let next = caller.accept_bi();
        let (to_phone, mut from_phone) =
            if is_known { next.await? } else { timeout(Duration::from_secs(10), next).await?? };
        let mut shown = [0; 32];
        let read = timeout(Duration::from_secs(10), from_phone.read_exact(&mut shown)).await;
        if !matches!(read, Ok(Ok(()))) || !is_same(&shown, &pass) {
            caller.close(VarInt::from_u32(1), b"");
            return Ok(());
        }
        is_known = true;
        tokio::spawn(async move {
            let Ok(mut app) = TcpStream::connect((Ipv4Addr::LOCALHOST, port)).await else { return };
            let _ = app.set_nodelay(true);
            let _ = carry(&mut app, from_phone, to_phone).await;
        });
    }
}

/// Takes the same time wherever the difference is, so it gives nothing away.
fn is_same(a: &Pass, b: &Pass) -> bool {
    std::hint::black_box(a.iter().zip(b).fold(0, |difference, (a, b)| difference | (a ^ b))) == 0
}

async fn carry(app: &mut TcpStream, from: iroh::endpoint::RecvStream, to: iroh::endpoint::SendStream) -> io::Result<()> {
    let mut far = tokio::io::join(from, to);
    tokio::io::copy_bidirectional_with_sizes(app, &mut far, 64 * 1024, 64 * 1024).await.map(|_| ())
}

/// The phone's end.
pub struct Calling {
    endpoint: Endpoint,
    connection: Connection,
    port: u16,
}

impl Calling {
    /// Finds the computer, and opens a port on this phone that leads to it.
    pub fn start(secret: [u8; 32], within: Duration) -> Result<Self> {
        runtime().block_on(async {
            // Looks the computer up, but isn't listed anywhere itself.
            let endpoint = Endpoint::builder(presets::N0)
                .clear_address_lookup()
                .address_lookup(PkarrResolver::n0_dns())
                .address_lookup(DnsAddressLookup::n0_dns())
                .min_relay_protocol_version(RelayProtocolVersion::V3)
                .transport_config(transport())
                .bind()
                .await?;
            let computer = EndpointAddr::new(SecretKey::from_bytes(&secret).public());
            let reached = timeout(within, endpoint.connect(computer, PROTOCOL)).await;
            let connection = match reached {
                Ok(Ok(connection)) => connection,
                failed => {
                    let _ = timeout(Duration::from_secs(1), endpoint.close()).await;
                    return Err(match failed {
                        Ok(Err(error)) => error.into(),
                        _ => "No answer in time".into(),
                    });
                }
            };
            let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await?;
            let port = listener.local_addr()?.port();
            let line = connection.clone();
            tokio::spawn(async move {
                loop {
                    let mut app = tokio::select! {
                        accepted = listener.accept() => match accepted { Ok((app, _)) => app, Err(_) => break },
                        _ = line.closed() => break,
                    };
                    let line = line.clone();
                    tokio::spawn(async move {
                        let _ = app.set_nodelay(true);
                        let Ok((to, from)) = line.open_bi().await else { return };
                        let _ = carry(&mut app, from, to).await;
                    });
                }
            });
            let calling = Self { endpoint, connection, port };
            // It always starts through a relay. The direct way is usually open a moment later, and so
            // much faster that it's worth the wait.
            for _ in 0..40 {
                if calling.is_direct() { break }
                tokio::time::sleep(Duration::from_millis(50)).await;
            }
            Ok(calling)
        })
    }

    pub fn port(&self) -> u16 {
        self.port
    }

    /// Whether it goes straight there at the moment, rather than through a relay.
    pub fn is_direct(&self) -> bool {
        self.connection.paths().iter().any(|path| path.is_selected() && path.is_ip())
    }

    pub fn is_open(&self) -> bool {
        self.connection.close_reason().is_none()
    }

    pub fn stop(&self) {
        self.connection.close(VarInt::from_u32(0), b"");
        let _ = runtime().block_on(async { timeout(Duration::from_secs(3), self.endpoint.close()).await });
    }
}
