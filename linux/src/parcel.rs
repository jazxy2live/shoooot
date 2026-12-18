//! Something to send to the phone, taken from a drop or the clipboard.

use crate::{hosts, shelf::Meta};
use std::{fs, path::PathBuf};

pub const MAX_FILE: u64 = 10 * 1024 * 1024;

/// One thing, before it's read, so that a big pile of files isn't in memory all at once.
pub enum Thing {
    File(PathBuf),
    Words(String),
    Picture(Vec<u8>),
}

/// Why something can't go, in the car's words.
pub type Refusal = String;

pub fn copy_first() -> Refusal {
    "Copy something first.".into()
}

fn is_link(text: &str) -> bool {
    let text = text.trim();
    (text.starts_with("http://") || text.starts_with("https://")) && !text.contains(char::is_whitespace)
}

fn files(uris: &[glib::GString]) -> Vec<Thing> {
    uris.iter().filter_map(|uri| glib::filename_from_uri(uri).ok()).map(|(path, _)| Thing::File(path)).collect()
}

fn words(text: &str) -> Option<Thing> {
    (!text.trim().is_empty()).then(|| Thing::Words(text.to_string()))
}

fn png(picture: &gdk_pixbuf::Pixbuf) -> Option<Thing> {
    picture.save_to_bufferv("png", &[]).ok().map(Thing::Picture)
}

/// Password managers mark what they copy. That's never sent without asking twice.
pub fn is_secret(targets: &[gdk::Atom]) -> bool {
    targets.iter().any(|target| {
        let name = target.name();
        name == "x-kde-passwordManagerHint" || name == "x-kde-passwordManagerHint/secret"
    })
}

pub fn has_something(targets: &[gdk::Atom]) -> bool {
    targets.iter().any(|target| {
        let name = target.name().to_string();
        name == "text/uri-list" || name == "UTF8_STRING" || name.starts_with("text/plain") || name.starts_with("image/")
    })
}

pub fn from_clipboard(clipboard: &gtk::Clipboard) -> Result<Vec<Thing>, Refusal> {
    let targets = clipboard.wait_for_targets().unwrap_or_default();
    let names: Vec<String> = targets.iter().map(|target| target.name().to_string()).collect();
    if names.iter().any(|name| name == "text/uri-list" || name == "x-special/gnome-copied-files") {
        let found = files(&clipboard.wait_for_uris());
        if !found.is_empty() {
            return Ok(found);
        }
    }
    if let Some(text) = clipboard.wait_for_text()
        && let Some(thing) = words(&text)
    {
        return Ok(vec![thing]);
    }
    if names.iter().any(|name| name.starts_with("image/"))
        && let Some(thing) = clipboard.wait_for_image().as_ref().and_then(png)
    {
        return Ok(vec![thing]);
    }
    Err(copy_first())
}

pub fn from_drop(data: &gtk::SelectionData) -> Result<Vec<Thing>, Refusal> {
    let found = files(&data.uris());
    if !found.is_empty() {
        return Ok(found);
    }
    if let Some(text) = data.text() {
        // Some programs drop a list of addresses as plain words.
        let lines: Vec<&str> = text.lines().map(str::trim).filter(|line| !line.is_empty()).collect();
        if !lines.is_empty() && lines.iter().all(|line| line.starts_with("file://")) {
            let uris: Vec<glib::GString> = lines.iter().map(|line| glib::GString::from(*line)).collect();
            return Ok(files(&uris));
        }
        if let Some(thing) = words(&text) {
            return Ok(vec![thing]);
        }
    }
    if let Some(thing) = data.pixbuf().as_ref().and_then(png) {
        return Ok(vec![thing]);
    }
    Err("I can't carry that.".into())
}

fn mime_of(path: &std::path::Path) -> String {
    let extension = path.extension().and_then(|e| e.to_str()).unwrap_or("").to_lowercase();
    match extension.as_str() {
        "png" => "image/png",
        "jpg" | "jpeg" => "image/jpeg",
        "gif" => "image/gif",
        "webp" => "image/webp",
        "bmp" => "image/bmp",
        "heic" => "image/heic",
        "pdf" => "application/pdf",
        "txt" => "text/plain",
        "mp4" => "video/mp4",
        "zip" => "application/zip",
        _ => "application/octet-stream",
    }
    .to_string()
}

fn describe(kind: &str, name: &str, mime: &str, file: &[u8]) -> Result<Meta, Refusal> {
    if file.len() as u64 > MAX_FILE {
        return Err("Over 10 MB. That's too heavy for me.".into());
    }
    Ok(Meta {
        kind: kind.into(),
        name: name.into(),
        mime: mime.into(),
        size: file.len() as i64,
        text: None,
        from: hosts::computer_name(),
        sent_at: crate::shelf::now_ms() as i64,
    })
}

/// Reads one thing, ready to go. Runs away from the screen, since a file can take a moment.
pub fn load(thing: Thing) -> Result<(Meta, Option<Vec<u8>>), Refusal> {
    match thing {
        Thing::File(path) => {
            let facts = fs::metadata(&path).map_err(|_| "I couldn't read that.".to_string())?;
            if facts.is_dir() {
                return Err("I can't carry folders. Zip it first.".into());
            }
            if facts.len() > MAX_FILE {
                return Err("Over 10 MB. That's too heavy for me.".into());
            }
            let file = fs::read(&path).map_err(|_| "I couldn't read that.".to_string())?;
            let mime = mime_of(&path);
            let name = path.file_name().map(|name| name.to_string_lossy().to_string()).unwrap_or_default();
            let meta = describe(if mime.starts_with("image/") { "image" } else { "file" }, &name, &mime, &file)?;
            Ok((meta, Some(file)))
        }
        Thing::Words(text) => {
            let link = is_link(&text);
            if !link && text.len() > 256 * 1024 {
                let file = text.into_bytes();
                return Ok((describe("file", "Text.txt", "text/plain", &file)?, Some(file)));
            }
            let mut meta = describe(if link { "link" } else { "text" }, "", "text/plain", &[])?;
            let text = if link { text.trim().to_string() } else { text };
            meta.size = text.chars().count() as i64;
            meta.text = Some(text);
            Ok((meta, None))
        }
        Thing::Picture(png) => {
            let now = glib::DateTime::now_local().map(|now| now.format("%Y-%m-%d at %H.%M.%S").map(|t| t.to_string()).unwrap_or_default());
            let name = format!("From PC {}.png", now.unwrap_or_default());
            Ok((describe("image", &name, "image/png", &png)?, Some(png)))
        }
    }
}
