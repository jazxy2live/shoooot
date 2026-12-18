//! The Shoooot icon in the panel, with the same menu as the car's settings button. Desktops that show
//! such icons use a standard everyone shares; on others, opening Shoooot from the apps does the same.

use gdk_pixbuf::prelude::*;
use ksni::{
    MenuItem,
    blocking::{Handle, TrayMethods},
    menu::{CheckmarkItem, StandardItem},
};

#[derive(Clone, Copy, Debug)]
pub enum Ask {
    Toggle,
    ShowEverything,
    Send,
    Pair,
    Reset,
    StartAtLogin(bool),
    Quit,
}

pub struct Tray {
    pub status: String,
    pub send_keys: Option<String>,
    pub show_keys: Option<String>,
    pub is_paired: bool,
    pub starts_at_login: bool,
    asks: async_channel::Sender<Ask>,
    icon: Vec<ksni::Icon>,
}

fn keys(spoken: &Option<String>) -> Vec<Vec<String>> {
    spoken
        .as_ref()
        .map(|keys| vec![keys.split('+').map(|key| if key == "Ctrl" { "Control".to_string() } else { key.to_string() }).collect()])
        .unwrap_or_default()
}

impl ksni::Tray for Tray {
    fn id(&self) -> String {
        "shoooot".into()
    }

    fn title(&self) -> String {
        "Shoooot".into()
    }

    fn icon_pixmap(&self) -> Vec<ksni::Icon> {
        self.icon.clone()
    }

    fn tool_tip(&self) -> ksni::ToolTip {
        ksni::ToolTip { title: "Shoooot".into(), description: self.status.clone(), ..Default::default() }
    }

    fn activate(&mut self, _x: i32, _y: i32) {
        let _ = self.asks.send_blocking(Ask::Toggle);
    }

    fn menu(&self) -> Vec<MenuItem<Self>> {
        let ask = |ask: Ask| Box::new(move |tray: &mut Self| { let _ = tray.asks.send_blocking(ask); }) as Box<dyn Fn(&mut Self) + Send>;
        let mut items: Vec<MenuItem<Self>> = vec![
            StandardItem { label: "Show everything".into(), shortcut: keys(&self.show_keys), activate: ask(Ask::ShowEverything), ..Default::default() }.into(),
            StandardItem { label: "Send to phone".into(), shortcut: keys(&self.send_keys), activate: ask(Ask::Send), ..Default::default() }.into(),
            StandardItem { label: self.status.clone(), enabled: false, ..Default::default() }.into(),
            MenuItem::Separator,
            StandardItem { label: "Pair a phone…".into(), activate: ask(Ask::Pair), ..Default::default() }.into(),
        ];
        if self.is_paired {
            items.push(StandardItem { label: "Reset pairing…".into(), activate: ask(Ask::Reset), ..Default::default() }.into());
        }
        items.push(
            CheckmarkItem {
                label: "Open at login".into(),
                checked: self.starts_at_login,
                activate: Box::new(|tray: &mut Self| {
                    tray.starts_at_login = !tray.starts_at_login;
                    let _ = tray.asks.send_blocking(Ask::StartAtLogin(tray.starts_at_login));
                }),
                ..Default::default()
            }
            .into(),
        );
        items.push(MenuItem::Separator);
        items.push(StandardItem { label: "Quit".into(), activate: ask(Ask::Quit), ..Default::default() }.into());
        items
    }
}

/// ARGB, as the panel wants it, from the app icon.
fn icon() -> Vec<ksni::Icon> {
    let loader = gdk_pixbuf::PixbufLoader::new();
    if loader.write(include_bytes!("../assets/tray.png")).is_err() || loader.close().is_err() {
        return Vec::new();
    }
    let Some(picture) = loader.pixbuf() else { return Vec::new() };
    let picture = picture.add_alpha(false, 0, 0, 0).unwrap_or(picture);
    let (width, height, stride) = (picture.width(), picture.height(), picture.rowstride() as usize);
    let bytes = picture.read_pixel_bytes();
    let mut data = Vec::with_capacity((width * height * 4) as usize);
    for y in 0..height as usize {
        for x in 0..width as usize {
            let at = y * stride + x * 4;
            let [r, g, b, a] = [bytes[at], bytes[at + 1], bytes[at + 2], bytes[at + 3]];
            data.extend_from_slice(&[a, r, g, b]);
        }
    }
    vec![ksni::Icon { width, height, data }]
}

pub fn start(asks: async_channel::Sender<Ask>) -> Option<Handle<Tray>> {
    let tray = Tray {
        status: String::new(),
        send_keys: None,
        show_keys: None,
        is_paired: false,
        starts_at_login: false,
        asks,
        icon: icon(),
    };
    tray.spawn().ok()
}
