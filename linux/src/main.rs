//! Shoooot for Linux. Things from the phone arrive in the top right of the screen, and Ctrl+Alt+8 sends
//! things back. It does what the Mac and Windows apps do, the same way; see PROTOCOL.md.

mod check;
mod desktop;
mod draw;
mod engine;
mod hosts;
mod key;
mod pair;
mod parcel;
mod road;
mod shelf;
mod shortcuts;
mod tray;

use engine::{Engine, Event, Outbox, Status};
use gtk::prelude::*;
use key::PairKey;
use pair::PairWindow;
use road::Road;
use serde::{Deserialize, Serialize};
use shelf::Shelf;
use std::{
    cell::RefCell,
    fs,
    io::{self, Write},
    os::unix::fs::OpenOptionsExt,
    path::PathBuf,
    process::ExitCode,
    rc::Rc,
    sync::{Arc, Mutex},
};

const VERSION: &str = env!("CARGO_PKG_VERSION");
/// The setup page that works from any network. Without internet, this computer has one of its own.
const SITE: &str = "https://jazxy2live.github.io/shoooot/app/";

#[derive(Default, Serialize, Deserialize)]
#[serde(default)]
struct Saved {
    phones: Vec<String>,
}

pub struct App {
    gtk: gtk::Application,
    home: PathBuf,
    key: RefCell<PairKey>,
    shelf: Arc<Mutex<Shelf>>,
    outgoing: Arc<Mutex<Shelf>>,
    engine: RefCell<Engine>,
    events: async_channel::Sender<Event>,
    road: Rc<Road>,
    saved: RefCell<Saved>,
    pairing: RefCell<Option<Rc<PairWindow>>>,
    tray: RefCell<Option<ksni::blocking::Handle<tray::Tray>>>,
    shortcuts: shortcuts::Shortcuts,
    /// Keeps it running with no window open.
    _hold: gio::ApplicationHoldGuard,
}

thread_local! {
    static APP: RefCell<Option<Rc<App>>> = const { RefCell::new(None) };
}

pub fn app() -> Rc<App> {
    APP.with(|app| app.borrow().clone().expect("the app has started"))
}

fn main() -> ExitCode {
    let arguments: Vec<String> = std::env::args().collect();
    match arguments.get(1).map(String::as_str) {
        Some("--version") => {
            println!("{VERSION}");
            return ExitCode::SUCCESS;
        }
        Some("--check") => return ExitCode::from(check::run(arguments.get(2).map(String::as_str).unwrap_or("vectors.json")).min(255) as u8),
        Some("--install") => {
            return match desktop::install() {
                Ok(()) => ExitCode::SUCCESS,
                Err(error) => {
                    eprintln!("Couldn't add Shoooot to your apps: {error}");
                    ExitCode::FAILURE
                }
            };
        }
        _ => {}
    }

    let home = desktop::data_home();
    let errors = home.join("errors.txt");
    std::panic::set_hook(Box::new(move |panic| {
        if let Ok(mut file) = fs::OpenOptions::new().create(true).append(true).open(&errors) {
            let when = glib::DateTime::now_local().ok().and_then(|now| now.format("%Y-%m-%d %H:%M:%S").ok()).unwrap_or_default();
            let _ = writeln!(file, "{when} {panic}");
        }
    }));

    // Windows that can be put where they belong: X11, through XWayland on a Wayland desktop.
    gdk::set_allowed_backends("x11,wayland");
    glib::set_prgname(Some("shoooot"));
    glib::set_application_name("Shoooot");
    let gtk = gtk::Application::new(Some(desktop::APP_ID), gio::ApplicationFlags::HANDLES_COMMAND_LINE);
    gtk.connect_startup(move |gtk| {
        if let Err(error) = start(gtk, home.clone()) {
            let dialog = gtk::MessageDialog::new(
                None::<&gtk::Window>,
                gtk::DialogFlags::MODAL,
                gtk::MessageType::Error,
                gtk::ButtonsType::Close,
                &format!("Shoooot can't start: {error}"),
            );
            dialog.run();
            dialog.close();
        }
    });
    gtk.connect_command_line(|_, line| {
        let arguments: Vec<String> = line.arguments().iter().map(|argument| argument.to_string_lossy().to_string()).collect();
        let is_again = line.is_remote();
        if APP.with(|app| app.borrow().is_none()) {
            return 1;
        }
        let app = app();
        match arguments.get(1).map(String::as_str) {
            Some("--send") => app.road.call(),
            Some("--show") => app.road.toggle(),
            Some("--background") if app.is_paired() => {}
            // Opening it again brings out what it has, so it's clear it's there.
            _ if app.is_paired() => app.road.show_everything(),
            _ => app.show_pairing(),
        }
        let _ = is_again;
        0
    });
    gtk.connect_shutdown(|_| {
        APP.with(|app| {
            if let Some(app) = app.borrow().as_ref() {
                app.engine.borrow_mut().stop();
                if let Some(tray) = app.tray.borrow_mut().take() {
                    tray.shutdown().wait();
                }
            }
        });
    });
    let code = gtk.run_with_args(&arguments);
    ExitCode::from(code.value().clamp(0, 255) as u8)
}

fn load_key(home: &std::path::Path) -> io::Result<PairKey> {
    let path = home.join("pair.key");
    if let Ok(bytes) = fs::read(&path)
        && let Ok(bytes) = <[u8; 32]>::try_from(bytes.as_slice())
    {
        return Ok(PairKey::new(bytes));
    }
    let fresh = PairKey::create();
    let mut file = fs::OpenOptions::new().create(true).write(true).truncate(true).mode(0o600).open(&path)?;
    file.write_all(&fresh.bytes)?;
    Ok(fresh)
}

fn start(gtk: &gtk::Application, home: PathBuf) -> io::Result<()> {
    fs::create_dir_all(&home)?;
    let shelf = Arc::new(Mutex::new(Shelf::open(home.join("items"))?));
    let outgoing = Arc::new(Mutex::new(Shelf::open(home.join("outgoing"))?));
    let key = load_key(&home)?;
    let saved: Saved = fs::read(home.join("settings.json")).ok().and_then(|bytes| serde_json::from_slice(&bytes).ok()).unwrap_or_default();
    let (events, heard) = async_channel::unbounded();
    let engine = Engine::start(key.clone(), shelf.clone(), outgoing.clone(), desktop::beside_exe("web"), events.clone())?;
    let road = Road::new(shelf.clone());
    let (pressed, keys) = async_channel::unbounded();
    let shortcuts = shortcuts::register(&desktop::exe(), pressed);
    let me = Rc::new(App {
        _hold: gtk.hold(),
        gtk: gtk.clone(),
        home,
        key: RefCell::new(key),
        shelf,
        outgoing,
        engine: RefCell::new(engine),
        events,
        road,
        saved: RefCell::new(saved),
        pairing: RefCell::new(None),
        tray: RefCell::new(None),
        shortcuts,
    });
    APP.with(|slot| *slot.borrow_mut() = Some(me.clone()));

    let context = glib::MainContext::default();
    context.spawn_local(async move {
        while let Ok(event) = heard.recv().await {
            app().heard(event);
        }
    });
    context.spawn_local(async move {
        while let Ok(key) = keys.recv().await {
            match key {
                shortcuts::Key::Send => app().road.call(),
                shortcuts::Key::Show => app().road.toggle(),
            }
        }
    });
    let (asks, asked) = async_channel::unbounded();
    *me.tray.borrow_mut() = tray::start(asks);
    context.spawn_local(async move {
        while let Ok(ask) = asked.recv().await {
            app().asked(ask);
        }
    });
    me.update_tray();
    glib::timeout_add_seconds_local(30, || {
        let app = app();
        app.shelf.lock().unwrap().prune();
        app.outgoing.lock().unwrap().prune();
        app.road.forget_missing();
        glib::ControlFlow::Continue
    });
    Ok(())
}

impl App {
    pub fn status(&self) -> Status {
        self.engine.borrow().status()
    }

    pub fn is_paired(&self) -> bool {
        !self.saved.borrow().phones.is_empty() || self.status().phone.is_some()
    }

    /// The phone that is listening right now, if one is.
    pub fn phone(&self) -> Option<String> {
        self.status().phone
    }

    pub fn phone_name(&self) -> String {
        self.phone().or_else(|| self.saved.borrow().phones.last().cloned()).unwrap_or_else(|| "your phone".into())
    }

    pub fn outbox(&self) -> Outbox {
        self.engine.borrow().outbox()
    }

    pub fn pair_link(&self) -> Option<String> {
        let status = self.status();
        let key = self.key.borrow();
        let name = hosts::computer_name();
        let site = status.is_reachable_from_afar.then_some(SITE);
        if !status.hosts.is_empty() {
            Some(key.pair_link(&name, &status.hosts, status.port, site))
        } else if status.is_reachable_from_afar {
            Some(key.pair_link(&name, &[format!("{}.local", hosts::host_name())], status.port, site))
        } else {
            None
        }
    }

    pub fn show_pairing(&self) {
        let pairing = {
            let mut slot = self.pairing.borrow_mut();
            match slot.as_ref() {
                Some(pairing) if pairing.is_visible() => pairing.clone(),
                _ => {
                    let pairing = PairWindow::new();
                    *slot = Some(pairing.clone());
                    pairing
                }
            }
        };
        pairing.present();
    }

    fn heard(&self, event: Event) {
        match event {
            Event::Incoming => self.road.expect(),
            Event::Arrived(id) => self.road.print(id),
            Event::NotKept(meta) => self.road.say_not_kept(meta),
            Event::PhonePaired(name) => {
                let is_first = {
                    let mut saved = self.saved.borrow_mut();
                    let is_first = saved.phones.is_empty();
                    saved.phones.retain(|phone| *phone != name);
                    saved.phones.push(name.clone());
                    is_first
                };
                self.save();
                // So that it's there after a restart, without anyone having to remember it.
                if is_first && !desktop::starts_at_login() {
                    let _ = desktop::set_starts_at_login(true);
                }
                let pairing = self.pairing.borrow().clone();
                if let Some(pairing) = pairing.filter(|pairing| pairing.is_visible()) {
                    pairing.show_welcome(&name, self.shortcuts.send.clone(), self.shortcuts.show.clone());
                }
                self.update_tray();
            }
            Event::Changed => {
                let pairing = self.pairing.borrow().clone();
                if let Some(pairing) = pairing.filter(|pairing| pairing.is_visible() && !pairing.is_welcoming())
                    && self.status().phone.is_none()
                {
                    pairing.show_code();
                }
                self.update_tray();
            }
        }
    }

    fn asked(&self, ask: tray::Ask) {
        match ask {
            tray::Ask::Toggle => {
                if self.is_paired() {
                    self.road.toggle()
                } else {
                    self.show_pairing()
                }
            }
            tray::Ask::ShowEverything => self.road.show_everything(),
            tray::Ask::Send => self.road.call(),
            tray::Ask::Pair => self.show_pairing(),
            tray::Ask::Reset => self.reset_pairing(),
            tray::Ask::StartAtLogin(is_on) => {
                let _ = desktop::set_starts_at_login(is_on);
                self.update_tray();
            }
            tray::Ask::Quit => self.gtk.quit(),
        }
    }

    fn save(&self) {
        if let Ok(bytes) = serde_json::to_vec(&*self.saved.borrow()) {
            let _ = fs::write(self.home.join("settings.json"), bytes);
        }
    }

    fn status_line(&self) -> String {
        let waiting = self.outgoing.lock().unwrap().items.len();
        if waiting > 0 {
            format!("{waiting} waiting for your phone")
        } else if let Some(phone) = self.phone() {
            format!("{phone} is listening")
        } else {
            "Open Shoooot on your phone to connect".into()
        }
    }

    fn update_tray(&self) {
        let (status, is_paired, starts) = (self.status_line(), self.is_paired(), desktop::starts_at_login());
        let (send, show) = (self.shortcuts.send.clone(), self.shortcuts.show.clone());
        if let Some(tray) = self.tray.borrow().as_ref() {
            tray.update(move |tray| {
                tray.status = status;
                tray.is_paired = is_paired;
                tray.starts_at_login = starts;
                tray.send_keys = send;
                tray.show_keys = show;
            });
        }
    }

    /// The same as the panel's, for the car's settings button.
    pub fn menu(&self) -> gtk::Menu {
        let menu = gtk::Menu::new();
        let add = |words: &str, keys: Option<&str>, action: Option<tray::Ask>| {
            let item = gtk::MenuItem::new();
            let row = gtk::Box::new(gtk::Orientation::Horizontal, 24);
            row.pack_start(&gtk::Label::new(Some(words)), false, false, 0);
            if let Some(keys) = keys {
                let label = gtk::Label::new(Some(keys));
                label.style_context().add_class("dim-label");
                row.pack_end(&label, false, false, 0);
            }
            item.add(&row);
            match action {
                Some(action) => {
                    item.connect_activate(move |_| app().asked(action));
                }
                None => item.set_sensitive(false),
            }
            menu.append(&item);
        };
        add("Show everything", self.shortcuts.show.as_deref(), Some(tray::Ask::ShowEverything));
        add("Send to phone", self.shortcuts.send.as_deref(), Some(tray::Ask::Send));
        add(&self.status_line(), None, None);
        menu.append(&gtk::SeparatorMenuItem::new());
        add("Pair a phone…", None, Some(tray::Ask::Pair));
        if !self.saved.borrow().phones.is_empty() {
            add("Reset pairing…", None, Some(tray::Ask::Reset));
        }
        let login = gtk::CheckMenuItem::with_label("Open at login");
        login.set_active(desktop::starts_at_login());
        login.connect_toggled(|login| app().asked(tray::Ask::StartAtLogin(login.is_active())));
        menu.append(&login);
        menu.append(&gtk::SeparatorMenuItem::new());
        add("Quit", None, Some(tray::Ask::Quit));
        menu.show_all();
        menu
    }

    /// Forgets every phone, makes a new key, and empties the shelf.
    fn reset_pairing(&self) {
        let dialog = gtk::MessageDialog::new(
            None::<&gtk::Window>,
            gtk::DialogFlags::MODAL,
            gtk::MessageType::Warning,
            gtk::ButtonsType::OkCancel,
            "Reset pairing?",
        );
        dialog.set_secondary_text(Some("Your phones will be disconnected, and everything they sent will be deleted from this computer."));
        let answer = dialog.run();
        dialog.close();
        if answer != gtk::ResponseType::Ok {
            return;
        }
        self.engine.borrow_mut().stop();
        let _ = fs::remove_file(self.home.join("pair.key"));
        let Ok(key) = load_key(&self.home) else { return };
        *self.key.borrow_mut() = key.clone();
        *self.saved.borrow_mut() = Saved::default();
        self.save();
        self.shelf.lock().unwrap().clear();
        self.outgoing.lock().unwrap().clear();
        match Engine::start(key, self.shelf.clone(), self.outgoing.clone(), desktop::beside_exe("web"), self.events.clone()) {
            Ok(engine) => *self.engine.borrow_mut() = engine,
            Err(_) => return,
        }
        self.road.forget_missing();
        if let Some(pairing) = self.pairing.borrow().as_ref() {
            pairing.reset();
        }
        self.show_pairing();
        self.update_tray();
    }
}
