//! Ctrl+Alt+7 and Ctrl+Alt+8 from anywhere. GNOME keeps shortcuts itself, and runs `shoooot --send`
//! for them; on other X11 desktops Shoooot listens for the keys. (Linux browsers use Alt and a number
//! for their tabs, so Shoooot adds Ctrl.)

use gio::prelude::*;
use std::{env, path::Path};
use x11rb::{
    connection::Connection,
    protocol::{
        Event,
        xproto::{ConnectionExt, GrabMode, ModMask},
    },
};

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Key {
    Send,
    Show,
}

/// What to press for each, as people write it.
pub struct Shortcuts {
    pub send: Option<String>,
    pub show: Option<String>,
}

const MEDIA_KEYS: &str = "org.gnome.settings-daemon.plugins.media-keys";
const CUSTOM: &str = "org.gnome.settings-daemon.plugins.media-keys.custom-keybinding";
const CUSTOM_PATH: &str = "/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings";

fn desktop_is(names: &[&str]) -> bool {
    let desktop = env::var("XDG_CURRENT_DESKTOP").unwrap_or_default().to_lowercase();
    names.iter().any(|name| desktop.split(':').any(|part| part == *name))
}

pub fn register(exe: &Path, pressed: async_channel::Sender<Key>) -> Shortcuts {
    if desktop_is(&["gnome", "ubuntu", "unity", "pop", "budgie"])
        && let Some(found) = with_gnome(exe)
    {
        return found;
    }
    let is_x11 = env::var("XDG_SESSION_TYPE").map(|kind| kind == "x11").unwrap_or(env::var_os("WAYLAND_DISPLAY").is_none());
    if is_x11 && let Some(found) = with_x11(pressed) {
        return found;
    }
    Shortcuts { send: None, show: None }
}

/// "<Control><Alt>8" as "Ctrl+Alt+8".
fn spoken(binding: &str) -> Option<String> {
    if binding.is_empty() {
        return None;
    }
    let mut words = Vec::new();
    let mut rest = binding;
    while let Some(start) = rest.strip_prefix('<') {
        let end = start.find('>')?;
        words.push(match &start[..end] {
            "Control" | "Primary" | "Ctrl" => "Ctrl".to_string(),
            "Super" => "Super".to_string(),
            "Shift" => "Shift".to_string(),
            "Alt" | "Mod1" => "Alt".to_string(),
            other => other.to_string(),
        });
        rest = &start[end + 1..];
    }
    words.push(rest.to_uppercase());
    Some(words.join("+"))
}

fn with_gnome(exe: &Path) -> Option<Shortcuts> {
    let schemas = gio::SettingsSchemaSource::default()?;
    schemas.lookup(MEDIA_KEYS, true)?;
    schemas.lookup(CUSTOM, true)?;
    let keys = gio::Settings::new(MEDIA_KEYS);
    let mut list: Vec<String> = keys.strv("custom-keybindings").iter().map(|path| path.to_string()).collect();
    let mut found = Vec::new();
    for (slot, name, binding, argument) in [
        ("shoooot-send", "Shoooot: send to phone", "<Control><Alt>8", "--send"),
        ("shoooot-show", "Shoooot: show everything", "<Control><Alt>7", "--show"),
    ] {
        let path = format!("{CUSTOM_PATH}/{slot}/");
        let one = gio::Settings::with_path(CUSTOM, &path);
        let _ = one.set_string("name", name);
        let _ = one.set_string("command", &format!("'{}' {argument}", exe.to_string_lossy().replace('\'', "'\\''")));
        // Someone may have chosen other keys for it. Those stay.
        if !list.contains(&path) || one.string("binding").is_empty() {
            let _ = one.set_string("binding", binding);
        }
        if !list.contains(&path) {
            list.push(path);
        }
        found.push(spoken(&one.string("binding")));
    }
    let list: Vec<&str> = list.iter().map(String::as_str).collect();
    keys.set_strv("custom-keybindings", list.as_slice()).ok()?;
    gio::Settings::sync();
    Some(Shortcuts { send: found[0].clone(), show: found[1].clone() })
}

/// Listens for the keys on the X server, as long as no other program has them.
fn with_x11(pressed: async_channel::Sender<Key>) -> Option<Shortcuts> {
    let (connection, screen) = x11rb::connect(None).ok()?;
    let root = connection.setup().roots.get(screen)?.root;
    let setup = connection.setup();
    let (first, last) = (setup.min_keycode, setup.max_keycode);
    let mapping = connection.get_keyboard_mapping(first, last - first + 1).ok()?.reply().ok()?;
    let per = mapping.keysyms_per_keycode as usize;
    let code_of = |keysym: u32| {
        mapping.keysyms.chunks(per).position(|syms| syms.contains(&keysym)).map(|i| first + i as u8)
    };
    let send_code = code_of(u32::from(b'8'))?;
    let show_code = code_of(u32::from(b'7'))?;
    let base = ModMask::CONTROL | ModMask::M1;
    // The same keys with Caps Lock or Num Lock on.
    let variants = [ModMask::from(0u16), ModMask::LOCK, ModMask::M2, ModMask::LOCK | ModMask::M2];
    for code in [send_code, show_code] {
        for extra in variants {
            connection.grab_key(true, root, base | extra, code, GrabMode::ASYNC, GrabMode::ASYNC).ok()?.check().ok()?;
        }
    }
    connection.flush().ok()?;
    std::thread::Builder::new()
        .name("shoooot-keys".into())
        .spawn(move || {
            while let Ok(event) = connection.wait_for_event() {
                if let Event::KeyPress(press) = event {
                    let key = if press.detail == send_code { Key::Send } else if press.detail == show_code { Key::Show } else { continue };
                    if pressed.send_blocking(key).is_err() {
                        break;
                    }
                }
            }
        })
        .ok()?;
    Some(Shortcuts { send: Some("Ctrl+Alt+8".into()), show: Some("Ctrl+Alt+7".into()) })
}
