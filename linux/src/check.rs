//! `shoooot --check vectors.json` proves this build agrees with the other apps.

use crate::{
    key::{PairKey, web64},
    road::link_in,
    shelf::{Meta, safe_name},
};
use base64::{Engine, engine::general_purpose::STANDARD};
use serde_json::Value;

pub fn run(path: &str) -> i32 {
    let vectors: Value = match std::fs::read(path).ok().and_then(|bytes| serde_json::from_slice(&bytes).ok()) {
        Some(vectors) => vectors,
        None => {
            println!("FAILED: can't read {path}");
            return 1;
        }
    };
    let text = |name: &str| vectors[name].as_str().unwrap_or_default().to_string();
    let key = PairKey::new(std::array::from_fn(|i| i as u8));
    let mut failures: Vec<String> = Vec::new();
    let mut expect = |what: &str, is_right: bool| {
        if !is_right {
            failures.push(what.to_string());
        }
    };

    let hosts: Vec<String> = vectors["hosts"].as_array().into_iter().flatten().filter_map(|host| host.as_str().map(String::from)).collect();
    let port = vectors["port"].as_u64().unwrap_or(0) as u16;
    let name = text("macName");
    expect("pairing link", key.pair_link(&name, &hosts, port, None) == text("pairLink"));
    expect("pairing link by the website", key.pair_link(&name, &hosts, port, Some("https://example.com/app/")) == text("siteLink"));
    expect("far secret", web64(&key.far_secret) == text("farSecret"));
    expect("far pass", web64(&key.far_pass) == text("farPass"));
    for sealed in vectors["boxes"].as_array().into_iter().flatten() {
        let field = |name: &str| sealed[name].as_str().unwrap_or_default();
        let opened = STANDARD.decode(field("sealed")).ok().and_then(|bytes| key.open(&bytes, field("purpose"), field("context")));
        expect(&format!("box {}", field("purpose")), opened.as_deref() == Some(field("plaintext").as_bytes()));
    }
    let mine = key.seal(&[1, 2, 3], "blob", "a");
    expect("own box", key.open(&mine, "blob", "a").as_deref() == Some(&[1, 2, 3][..]));
    expect("a box doesn't open for the wrong item", key.open(&mine, "blob", "b").is_none());

    expect("safe name: path", safe_name("../../evil.txt", "text/plain") == "evil.txt");
    expect("safe name: hidden", safe_name(".bashrc", "text/plain") == "bashrc.txt");
    expect("safe name: nothing", safe_name("", "image/png") == "File.png");
    expect("safe name: long", safe_name(&"é".repeat(200), "image/png").len() <= 166);
    let link = |words: &str| link_in(&Meta { kind: "text".into(), text: Some(words.into()), ..Default::default() });
    expect("link in text", link("see https://youtu.be/abc?t=4, so good").as_deref() == Some("https://youtu.be/abc?t=4"));
    expect("no link in text", link("at 4:30, v2.0").is_none());

    if failures.is_empty() {
        println!("all good");
        0
    } else {
        println!("FAILED: {}", failures.join(", "));
        failures.len() as i32
    }
}
