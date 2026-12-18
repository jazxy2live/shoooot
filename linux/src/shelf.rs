//! Things and their files on disk, for 24 hours.

use serde::{Deserialize, Serialize};
use std::{
    collections::{HashMap, HashSet},
    fs, io,
    path::{Path, PathBuf},
    time::{SystemTime, UNIX_EPOCH},
};

pub const LIFETIME_MS: u64 = 24 * 60 * 60 * 1000;

pub fn now_ms() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0)
}

/// What something is, as both sides describe it.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct Meta {
    pub kind: String,
    pub name: String,
    pub mime: String,
    pub size: i64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    pub from: String,
    #[serde(rename = "sentAt")]
    pub sent_at: i64,
}

impl Meta {
    pub fn has_file(&self) -> bool {
        self.kind == "image" || self.kind == "file"
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Item {
    pub id: String,
    pub meta: Meta,
    pub arrived_at: u64,
    pub expires_at: u64,
    pub is_ready: bool,
}

#[derive(Default, Serialize, Deserialize)]
struct Index {
    items: Vec<Item>,
    removed: HashMap<String, u64>,
}

pub struct Shelf {
    /// Newest first.
    pub items: Vec<Item>,
    /// Ids removed by hand, kept until they would have expired so they can't come back.
    removed: HashMap<String, u64>,
    root: PathBuf,
}

impl Shelf {
    pub fn open(root: PathBuf) -> io::Result<Self> {
        fs::create_dir_all(&root)?;
        let index: Index = fs::read(root.join("index.json"))
            .ok()
            .and_then(|bytes| serde_json::from_slice(&bytes).ok())
            .unwrap_or_default();
        let mut shelf = Self { items: Vec::new(), removed: index.removed, root };
        shelf.items = index
            .items
            .into_iter()
            .filter(|item| !item.meta.has_file() || (item.is_ready && shelf.path_of(item).exists()))
            .collect();
        shelf.prune();
        Ok(shelf)
    }

    pub fn find(&self, id: &str) -> Option<&Item> {
        self.items.iter().find(|item| item.id == id)
    }

    pub fn was_removed(&self, id: &str) -> bool {
        self.removed.contains_key(id)
    }

    pub fn path_of(&self, item: &Item) -> PathBuf {
        self.root.join(&item.id).join(safe_name(&item.meta.name, &item.meta.mime))
    }

    /// Puts something on the shelf. None if it was removed before.
    pub fn accept(&mut self, id: &str, meta: &Meta) -> Option<Item> {
        if self.was_removed(id) {
            return None;
        }
        if let Some(item) = self.find(id) {
            return Some(item.clone());
        }
        let now = now_ms();
        let item = Item {
            id: id.to_string(),
            meta: meta.clone(),
            arrived_at: now,
            expires_at: now + LIFETIME_MS,
            is_ready: !meta.has_file(),
        };
        self.items.insert(0, item.clone());
        self.save();
        Some(item)
    }

    /// Where the file for this item goes, if it's still wanted.
    pub fn place_for(&self, id: &str) -> Option<PathBuf> {
        self.find(id).map(|item| self.path_of(item))
    }

    /// Marks a file as all there. False if the item left the shelf while it was being written.
    pub fn finish(&mut self, id: &str) -> bool {
        let Some(item) = self.items.iter_mut().find(|item| item.id == id) else {
            self.delete_folder(id);
            return false;
        };
        item.is_ready = true;
        self.save();
        true
    }

    /// Takes things off the shelf for good.
    pub fn remove(&mut self, ids: &[String]) {
        for item in self.items.iter().filter(|item| ids.contains(&item.id)) {
            self.removed.insert(item.id.clone(), item.expires_at);
        }
        self.drop_items(ids);
    }

    pub fn drop_items(&mut self, ids: &[String]) {
        let before = self.items.len();
        self.items.retain(|item| !ids.contains(&item.id));
        if self.items.len() == before {
            return;
        }
        for id in ids {
            self.delete_folder(id);
        }
        self.save();
    }

    pub fn clear(&mut self) {
        let all: Vec<String> = self.items.iter().map(|item| item.id.clone()).collect();
        self.drop_items(&all);
        self.removed.clear();
        self.save();
    }

    pub fn prune(&mut self) {
        let now = now_ms();
        self.removed.retain(|_, until| *until > now);
        let old: Vec<String> = self.items.iter().filter(|item| item.expires_at <= now).map(|item| item.id.clone()).collect();
        self.drop_items(&old);
        let known: HashSet<&str> = self.items.iter().map(|item| item.id.as_str()).collect();
        let strays: Vec<String> = fs::read_dir(&self.root)
            .into_iter()
            .flatten()
            .flatten()
            .filter_map(|entry| entry.file_name().into_string().ok())
            .filter(|name| name.len() == 32 && !known.contains(name.as_str()))
            .collect();
        for id in strays {
            self.delete_folder(&id);
        }
    }

    fn save(&self) {
        let index = Index { items: self.items.clone(), removed: self.removed.clone() };
        let path = self.root.join("index.json");
        let part = self.root.join("index.json.part");
        if let Ok(bytes) = serde_json::to_vec(&index) {
            if fs::write(&part, bytes).is_ok() {
                let _ = fs::rename(&part, &path);
            }
        }
    }

    fn delete_folder(&self, id: &str) {
        if id.len() == 32 && id.bytes().all(|b| b.is_ascii_hexdigit()) {
            let _ = fs::remove_dir_all(self.root.join(id));
        }
    }
}

/// Writes a file so that it's either all there or not there at all.
pub fn write_whole(path: &Path, bytes: &[u8]) -> io::Result<()> {
    if let Some(folder) = path.parent() {
        fs::create_dir_all(folder)?;
    }
    let mut part = path.as_os_str().to_owned();
    part.push(".part");
    fs::write(&part, bytes)?;
    fs::rename(&part, path)
}

/// A name from another device, made safe to use as a file name here.
pub fn safe_name(name: &str, mime: &str) -> String {
    let last = name.rsplit(['/', '\\']).next().unwrap_or("");
    let clean: String = last.chars().map(|c| if c.is_control() || c == '/' { '-' } else { c }).collect();
    let clean = clean.trim().trim_start_matches('.').trim_end_matches(['.', ' ']);
    let (mut stem, mut extension) = match clean.rfind('.') {
        Some(dot) if dot > 0 => (clean[..dot].to_string(), clean[dot..].to_string()),
        _ => (clean.to_string(), String::new()),
    };
    if extension.is_empty() {
        extension = match mime {
            "image/png" => ".png",
            "image/jpeg" => ".jpg",
            "image/webp" => ".webp",
            "image/gif" => ".gif",
            "text/plain" => ".txt",
            "application/pdf" => ".pdf",
            _ => "",
        }
        .to_string();
    }
    if stem.is_empty() {
        stem = "File".to_string();
    }
    // Linux allows 255 bytes in a name.
    stem = cut(&stem, 150);
    extension = cut(&extension, 16);
    stem + &extension
}

fn cut(text: &str, bytes: usize) -> String {
    let mut end = text.len().min(bytes);
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    text[..end].to_string()
}
