//! Takes in what phones send, and sends things to the phone that is listening. See PROTOCOL.md.

use crate::{
    hosts,
    key::{PairKey, hex, random},
    shelf::{Meta, Shelf, write_whole},
};
use base64::{Engine as _, engine::general_purpose::STANDARD};
use serde_json::{Value, json};
use shoooot_far::Answering;
use std::{
    io,
    net::{Ipv4Addr, TcpListener as StdListener},
    path::PathBuf,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
    },
    time::Duration,
};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{
        TcpListener, TcpStream,
        tcp::{OwnedReadHalf, OwnedWriteHalf},
    },
    runtime::Runtime,
    sync::Notify,
    task::JoinHandle,
    time::timeout,
};

const USUAL_PORT: u16 = 47240;
const MAX_BLOB: usize = 10 * 1024 * 1024 + 28;
const MAX_FRAME: usize = 2 * 1024 * 1024;
/// How long one item may take. From afar and through a relay, a big one needs minutes.
pub const PATIENCE: Duration = Duration::from_secs(600);

pub enum Event {
    /// Something is on its way. The car sets off while the bytes are still in the air.
    Incoming,
    Arrived(String),
    PhonePaired(String),
    NotKept(Meta),
    Changed,
}

#[derive(Default, Clone)]
pub struct Status {
    pub port: u16,
    pub hosts: Vec<String>,
    /// Whether phones on other networks can get here too.
    pub is_reachable_from_afar: bool,
    /// The phone that is listening right now, if one is.
    pub phone: Option<String>,
}

pub struct Engine {
    inner: Arc<Inner>,
    runtime: Option<Runtime>,
}

struct Inner {
    key: PairKey,
    shelf: Arc<Mutex<Shelf>>,
    outgoing: Arc<Mutex<Shelf>>,
    site: PathBuf,
    events: async_channel::Sender<Event>,
    status: Mutex<Status>,
    errand: Notify,
    line: Mutex<Option<Arc<PhoneLine>>>,
    is_stopped: AtomicBool,
}

type Result<T> = std::result::Result<T, Box<dyn std::error::Error + Send + Sync>>;

fn trouble(what: &str) -> Box<dyn std::error::Error + Send + Sync> {
    io::Error::other(what.to_string()).into()
}

impl Engine {
    pub fn start(
        key: PairKey,
        shelf: Arc<Mutex<Shelf>>,
        outgoing: Arc<Mutex<Shelf>>,
        site: PathBuf,
        events: async_channel::Sender<Event>,
    ) -> io::Result<Self> {
        let runtime = tokio::runtime::Builder::new_multi_thread().worker_threads(2).thread_name("shoooot").enable_all().build()?;
        let listener = StdListener::bind((Ipv4Addr::UNSPECIFIED, USUAL_PORT)).or_else(|_| StdListener::bind((Ipv4Addr::UNSPECIFIED, 0)))?;
        listener.set_nonblocking(true)?;
        let port = listener.local_addr()?.port();
        let inner = Arc::new(Inner {
            key,
            shelf,
            outgoing,
            site,
            events,
            status: Mutex::new(Status { port, hosts: hosts::find(), ..Default::default() }),
            errand: Notify::new(),
            line: Mutex::new(None),
            is_stopped: AtomicBool::new(false),
        });
        let listener = {
            let _entered = runtime.enter();
            TcpListener::from_std(listener)?
        };
        runtime.spawn(accept_all(inner.clone(), listener));
        runtime.spawn(watch_networks(inner.clone()));
        open_far_door(inner.clone(), port);
        Ok(Self { inner, runtime: Some(runtime) })
    }

    pub fn status(&self) -> Status {
        self.inner.status.lock().unwrap().clone()
    }

    /// Hands things over to go to the phone. Works from any thread.
    pub fn outbox(&self) -> Outbox {
        Outbox(self.inner.clone())
    }

    pub fn stop(&mut self) {
        self.inner.is_stopped.store(true, Ordering::SeqCst);
        if let Some(line) = self.inner.line.lock().unwrap().take() {
            line.hang_up();
        }
        self.inner.errand.notify_one();
        if let Some(runtime) = self.runtime.take() {
            runtime.shutdown_timeout(Duration::from_millis(500));
        }
    }
}

#[derive(Clone)]
pub struct Outbox(Arc<Inner>);

impl Outbox {
    /// Sends something to the phone now, or as soon as it's around.
    pub fn send(&self, meta: Meta, file: Option<Vec<u8>>) -> io::Result<()> {
        let id = hex(&random::<16>());
        let place = {
            let mut outgoing = self.0.outgoing.lock().unwrap();
            outgoing.accept(&id, &meta);
            outgoing.place_for(&id)
        };
        if let (Some(file), Some(place)) = (file, place) {
            if let Err(error) = write_whole(&place, &file) {
                self.0.outgoing.lock().unwrap().drop_items(&[id]);
                return Err(error);
            }
            self.0.outgoing.lock().unwrap().finish(&id);
        }
        self.0.errand.notify_one();
        Ok(())
    }
}

impl Drop for Engine {
    fn drop(&mut self) {
        self.stop();
    }
}

impl Inner {
    fn tell(&self, event: Event) {
        if !self.is_stopped.load(Ordering::SeqCst) {
            let _ = self.events.force_send(event);
        }
    }

    fn change(&self, change: impl FnOnce(&mut Status)) {
        change(&mut self.status.lock().unwrap());
        self.tell(Event::Changed);
    }
}

/// Lets phones in from other networks too. They arrive at the same port as the ones on this one.
fn open_far_door(inner: Arc<Inner>, port: u16) {
    let (secret, pass) = (inner.key.far_secret, inner.key.far_pass);
    std::thread::Builder::new()
        .name("shoooot-far-door".into())
        .spawn(move || {
            let Ok(door) = Answering::start(secret, pass, port) else { return };
            while !inner.is_stopped.load(Ordering::SeqCst) {
                let is_reachable = door.is_reachable(Duration::from_secs(4));
                if is_reachable != inner.status.lock().unwrap().is_reachable_from_afar {
                    inner.change(|status| status.is_reachable_from_afar = is_reachable);
                }
                for _ in 0..(if is_reachable { 30 } else { 3 }) {
                    if inner.is_stopped.load(Ordering::SeqCst) {
                        break;
                    }
                    std::thread::sleep(Duration::from_secs(1));
                }
            }
            door.stop();
        })
        .expect("the system can start threads");
}

async fn watch_networks(inner: Arc<Inner>) {
    loop {
        tokio::time::sleep(Duration::from_secs(5)).await;
        let hosts = tokio::task::spawn_blocking(hosts::find).await.unwrap_or_default();
        if hosts != inner.status.lock().unwrap().hosts {
            inner.change(|status| status.hosts = hosts);
        }
    }
}

async fn accept_all(inner: Arc<Inner>, listener: TcpListener) {
    loop {
        match listener.accept().await {
            Ok((stream, _)) => {
                let inner = inner.clone();
                tokio::spawn(async move {
                    // A stranger, or a phone that dropped out. A real phone will try again.
                    let _ = serve(inner, stream).await;
                });
            }
            Err(_) => tokio::time::sleep(Duration::from_millis(500)).await,
        }
    }
}

async fn within<T>(seconds: u64, work: impl Future<Output = io::Result<T>>) -> Result<T> {
    Ok(timeout(Duration::from_secs(seconds), work).await.map_err(|_| trouble("Took too long"))??)
}

async fn read_exact(stream: &mut (impl AsyncReadExt + Unpin), count: usize) -> io::Result<Vec<u8>> {
    let mut bytes = vec![0; count];
    stream.read_exact(&mut bytes).await?;
    Ok(bytes)
}

async fn read_frame(stream: &mut (impl AsyncReadExt + Unpin), limit: usize) -> io::Result<Vec<u8>> {
    let length = stream.read_u32().await? as usize;
    if !(28..=limit).contains(&length) {
        return Err(io::Error::other("Not a frame"));
    }
    read_exact(stream, length).await
}

async fn write_frame(stream: &mut (impl AsyncWriteExt + Unpin), sealed: &[u8]) -> io::Result<()> {
    let mut frame = (sealed.len() as u32).to_be_bytes().to_vec();
    frame.extend_from_slice(sealed);
    stream.write_all(&frame).await
}

fn read_json(bytes: &[u8]) -> Result<Value> {
    Ok(serde_json::from_slice(bytes)?)
}

fn short(name: &str) -> String {
    name.chars().take(80).collect()
}

async fn reply(inner: &Inner, stream: &mut (impl AsyncWriteExt + Unpin), status: &str, context: &str) -> io::Result<()> {
    let answer = serde_json::to_vec(&json!({ "status": status })).expect("is JSON");
    write_frame(stream, &inner.key.seal(&answer, "reply", context)).await
}

async fn serve(inner: Arc<Inner>, mut stream: TcpStream) -> Result<()> {
    stream.set_nodelay(true)?;
    let greeting = within(5, read_exact(&mut stream, 4)).await?;
    if greeting == b"GET " {
        return timeout(Duration::from_secs(120), answer_browser(&inner, &mut stream)).await.map_err(|_| trouble("Took too long"))?;
    }
    if greeting != b"SHT1" {
        return Ok(());
    }
    let sealed = within(5, read_frame(&mut stream, MAX_FRAME)).await?;
    let opening = read_json(&inner.key.open(&sealed, "offer", "direct").ok_or_else(|| trouble("A stranger"))?)?;
    if let Some(device) = opening.get("device").and_then(Value::as_str) {
        reply(&inner, &mut stream, "ok", "hello").await?;
        inner.tell(Event::PhonePaired(short(device)));
    } else if let Some(name) = opening.get("listen").and_then(Value::as_str) {
        let nonce = opening.get("nonce").and_then(Value::as_str).ok_or_else(|| trouble("No nonce"))?.to_string();
        reply(&inner, &mut stream, "ok", &nonce).await?;
        keep(inner, PhoneLine::new(short(name), nonce, stream)).await;
    } else {
        take_item(&inner, &mut stream, &opening).await?;
    }
    Ok(())
}

async fn take_item(inner: &Inner, stream: &mut TcpStream, offer: &Value) -> Result<()> {
    let id = offer.get("id").and_then(Value::as_str).ok_or_else(|| trouble("No id"))?.to_string();
    let size = offer.get("size").and_then(Value::as_i64).ok_or_else(|| trouble("No size"))?;
    if id.len() != 32 || !id.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')) || !(0..=MAX_BLOB as i64).contains(&size) {
        return Ok(());
    }
    let sealed_meta = STANDARD.decode(offer.get("meta").and_then(Value::as_str).ok_or_else(|| trouble("No meta"))?)?;
    let meta: Meta = serde_json::from_slice(&inner.key.open(&sealed_meta, "meta", &id).ok_or_else(|| trouble("Not ours"))?)?;

    let answer = {
        let mut shelf = inner.shelf.lock().unwrap();
        // Removed here already: say we have it, so the phone stops sending.
        if shelf.was_removed(&id) || shelf.find(&id).is_some_and(|item| item.is_ready) {
            "have"
        } else {
            inner.tell(Event::Incoming);
            if meta.has_file() {
                "go"
            } else {
                if shelf.accept(&id, &meta).is_some() {
                    inner.tell(Event::Arrived(id.clone()));
                }
                "have"
            }
        }
    };
    reply(inner, stream, answer, &id).await?;
    if answer != "go" {
        return Ok(());
    }

    let sealed = timeout(PATIENCE, read_exact(stream, size as usize)).await.map_err(|_| trouble("Took too long"))??;
    let Some(file) = inner.key.open(&sealed, "blob", &id) else {
        reply(inner, stream, "no", &id).await?;
        return Ok(());
    };
    let place = {
        let mut shelf = inner.shelf.lock().unwrap();
        match shelf.accept(&id, &meta) {
            None => None,
            Some(_) => shelf.place_for(&id),
        }
    };
    let is_kept = match place {
        // Removed while it was coming.
        None => true,
        Some(place) => match tokio::task::spawn_blocking(move || write_whole(&place, &file)).await {
            Ok(Ok(())) => {
                let mut shelf = inner.shelf.lock().unwrap();
                if shelf.finish(&id) {
                    inner.tell(Event::Arrived(id.clone()));
                    true
                } else {
                    shelf.was_removed(&id)
                }
            }
            _ => {
                inner.shelf.lock().unwrap().drop_items(&[id.clone()]);
                false
            }
        },
    };
    reply(inner, stream, if is_kept { "ok" } else { "no" }, &id).await?;
    Ok(())
}

/// The page for installing the app, for a phone that can't reach the website.
async fn answer_browser(inner: &Inner, stream: &mut TcpStream) -> Result<()> {
    let mut line = Vec::new();
    while line.len() < 2048 {
        let byte = stream.read_u8().await?;
        if byte == b'\r' || byte == b'\n' {
            break;
        }
        line.push(byte);
    }
    let path = String::from_utf8_lossy(&line).split(' ').next().unwrap_or("").to_string();
    // Only these, by name: nothing a stranger types reaches the disk.
    let page = match path.as_str() {
        "/" => Some(("index.html", "text/html; charset=utf-8")),
        "/car.png" => Some(("car.png", "image/png")),
        "/personalize.js" => Some(("personalize.js", "text/javascript")),
        "/shoooot.apk" => Some(("shoooot.apk", "application/vnd.android.package-archive")),
        _ => None,
    };
    let found = match page {
        Some((file, kind)) => tokio::fs::read(inner.site.join(file)).await.ok().map(|body| (kind, body)),
        None => None,
    };
    let (status, kind, body) = match found {
        Some((kind, body)) => ("200 OK", kind, body),
        None => ("404 Not Found", "text/plain", b"Nothing here".to_vec()),
    };
    let head = format!(
        "HTTP/1.1 {status}\r\nContent-Type: {kind}\r\nContent-Length: {}\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n",
        body.len()
    );
    stream.write_all(head.as_bytes()).await?;
    stream.write_all(&body).await?;
    // Closing with the rest of the request unread would cut the answer short.
    let mut rest = [0; 4096];
    while stream.read(&mut rest).await? > 0 {}
    Ok(())
}

/// A phone that is listening. One thing at a time goes down it, and each is answered.
struct PhoneLine {
    name: String,
    nonce: String,
    writer: tokio::sync::Mutex<OwnedWriteHalf>,
    mail: async_channel::Receiver<Vec<u8>>,
    reader: Mutex<Option<JoinHandle<()>>>,
    is_over: Arc<AtomicBool>,
}

impl PhoneLine {
    fn new(name: String, nonce: String, stream: TcpStream) -> Arc<Self> {
        let (reader, writer) = stream.into_split();
        let (post, mail) = async_channel::unbounded();
        Arc::new(Self {
            name,
            nonce,
            writer: tokio::sync::Mutex::new(writer),
            mail,
            reader: Mutex::new(Some(tokio::spawn(Self::listen(reader, post)))),
            is_over: Arc::new(AtomicBool::new(false)),
        })
    }

    /// Reads everything the phone says, so that its hanging up is noticed at once.
    async fn listen(mut reader: OwnedReadHalf, post: async_channel::Sender<Vec<u8>>) {
        while let Ok(frame) = read_frame(&mut reader, 4096).await {
            if post.send(frame).await.is_err() {
                break;
            }
        }
    }

    fn is_over(&self) -> bool {
        self.is_over.load(Ordering::SeqCst) || self.reader.lock().unwrap().as_ref().is_none_or(JoinHandle::is_finished)
    }

    fn hang_up(&self) {
        self.is_over.store(true, Ordering::SeqCst);
        if let Some(reader) = self.reader.lock().unwrap().take() {
            reader.abort();
        }
        self.mail.close();
    }

    async fn send(&self, key: &PairKey, id: &str, meta: &Meta, file: Option<Vec<u8>>) -> Result<bool> {
        let blob = file.map(|file| key.seal(&file, "blob", id)).unwrap_or_default();
        self.push(key, json!({ "id": id, "meta": meta, "size": blob.len() })).await?;
        if !blob.is_empty() {
            self.writer.lock().await.write_all(&blob).await?;
        }
        self.answer(key, id, PATIENCE).await
    }

    async fn ping(&self, key: &PairKey) -> Result<()> {
        self.push(key, json!({ "ping": true })).await?;
        self.answer(key, &self.nonce, Duration::from_secs(10)).await.map(|_| ())
    }

    async fn push(&self, key: &PairKey, push: Value) -> Result<()> {
        if self.is_over() {
            return Err(trouble("The phone hung up"));
        }
        let sealed = key.seal(&serde_json::to_vec(&push)?, "push", &self.nonce);
        write_frame(&mut *self.writer.lock().await, &sealed).await?;
        Ok(())
    }

    async fn answer(&self, key: &PairKey, context: &str, within: Duration) -> Result<bool> {
        let sealed = timeout(within, self.mail.recv()).await.map_err(|_| trouble("No answer"))?.map_err(|_| trouble("Hung up"))?;
        let answer = read_json(&key.open(&sealed, "reply", context).ok_or_else(|| trouble("Not ours"))?)?;
        Ok(answer.get("status").and_then(Value::as_str) == Some("ok"))
    }
}

/// Runs for as long as a phone stays on the line.
async fn keep(inner: Arc<Inner>, call: Arc<PhoneLine>) {
    // The same phone calling again, usually after changing networks.
    if let Some(old) = inner.line.lock().unwrap().replace(call.clone()) {
        old.hang_up();
    }
    inner.change(|status| status.phone = Some(call.name.clone()));
    let is_current = || inner.line.lock().unwrap().as_ref().is_some_and(|line| Arc::ptr_eq(line, &call));
    let result: Result<()> = async {
        while is_current() && !inner.is_stopped.load(Ordering::SeqCst) {
            let next = {
                let outgoing = inner.outgoing.lock().unwrap();
                outgoing.items.iter().rev().find(|item| item.is_ready).map(|item| (item.clone(), outgoing.path_of(item)))
            };
            if let Some((item, path)) = next {
                let file = if item.meta.has_file() { Some(tokio::fs::read(&path).await?) } else { None };
                let is_kept = call.send(&inner.key, &item.id, &item.meta, file).await?;
                inner.outgoing.lock().unwrap().drop_items(&[item.id.clone()]);
                if !is_kept {
                    inner.tell(Event::NotKept(item.meta));
                }
            } else if call.is_over() {
                break;
            } else {
                // A line that isn't used looks the same as one that is dead.
                let ended = tokio::select! {
                    _ = inner.errand.notified() => false,
                    _ = call.mail.recv() => true,
                    _ = tokio::time::sleep(Duration::from_secs(45)) => { call.ping(&inner.key).await?; false }
                };
                if ended {
                    break;
                }
            }
        }
        Ok(())
    }
    .await;
    let _ = result;
    // Hung up. What's left waits for the next call.
    call.hang_up();
    let mut line = inner.line.lock().unwrap();
    if line.as_ref().is_some_and(|line| Arc::ptr_eq(line, &call)) {
        *line = None;
        drop(line);
        inner.change(|status| status.phone = None);
    }
}
