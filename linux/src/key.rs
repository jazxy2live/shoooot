//! The secret a computer shares with its phones. Everything else derives from it; see PROTOCOL.md.

use aes_gcm::{
    Aes256Gcm, KeyInit, Nonce,
    aead::{Aead, Payload},
};
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use hkdf::Hkdf;
use sha2::Sha256;

#[derive(Clone)]
pub struct PairKey {
    pub bytes: [u8; 32],
    seal: Aes256Gcm,
    /// Says where a phone on another network can call this computer.
    pub far_secret: [u8; 32],
    /// Gets it past the door when it does.
    pub far_pass: [u8; 32],
}

pub fn random<const N: usize>() -> [u8; N] {
    let mut bytes = [0; N];
    getrandom::fill(&mut bytes).expect("the system has randomness");
    bytes
}

pub fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

pub fn web64(bytes: &[u8]) -> String {
    URL_SAFE_NO_PAD.encode(bytes)
}

impl PairKey {
    pub fn new(bytes: [u8; 32]) -> Self {
        let seal = Aes256Gcm::new_from_slice(&derive(&bytes, "seal")).expect("32 bytes is a key");
        Self { bytes, seal, far_secret: derive(&bytes, "far"), far_pass: derive(&bytes, "far-pass") }
    }

    pub fn create() -> Self {
        Self::new(random())
    }

    pub fn seal(&self, plain: &[u8], purpose: &str, context: &str) -> Vec<u8> {
        let nonce: [u8; 12] = random();
        let aad = label(purpose, context);
        let sealed = self
            .seal
            .encrypt(Nonce::from_slice(&nonce), Payload { msg: plain, aad: aad.as_bytes() })
            .expect("sealing can't fail");
        [nonce.as_slice(), &sealed].concat()
    }

    /// None if it wasn't sealed with this key, for this purpose and context.
    pub fn open(&self, sealed: &[u8], purpose: &str, context: &str) -> Option<Vec<u8>> {
        if sealed.len() < 28 {
            return None;
        }
        let aad = label(purpose, context);
        self.seal.decrypt(Nonce::from_slice(&sealed[..12]), Payload { msg: &sealed[12..], aad: aad.as_bytes() }).ok()
    }

    /// The address in the QR code. It has a page for installing the app: the one on the website, or this
    /// computer's own if there's no internet. The key is after the #, which browsers never send.
    pub fn pair_link(&self, name: &str, hosts: &[String], port: u16, site: Option<&str>) -> String {
        let page = match site {
            Some(site) => site.to_string(),
            None => format!("http://{}:{port}/", hosts[0]),
        };
        format!(
            "{page}#v=1&k={}&h={}&p={port}&n={}",
            web64(&self.bytes),
            encode(&hosts.join(",")),
            encode(name)
        )
    }
}

/// HKDF-SHA256 with an empty salt.
fn derive(key: &[u8; 32], info: &str) -> [u8; 32] {
    let mut out = [0; 32];
    Hkdf::<Sha256>::new(None, key).expand(format!("shoooot/v1/{info}").as_bytes(), &mut out).expect("32 bytes is in range");
    out
}

fn label(purpose: &str, context: &str) -> String {
    format!("shoooot/v1/{purpose}/{context}")
}

/// Percent-encoding that leaves only letters, digits and `-_.~` as they are.
fn encode(text: &str) -> String {
    text.bytes()
        .map(|b| match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => (b as char).to_string(),
            _ => format!("%{b:02X}"),
        })
        .collect()
}
