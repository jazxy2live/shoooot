//! Shows the code for a phone to scan, and a welcome once one has.

use crate::{
    app, desktop,
    draw::{self, Car},
};
use gtk::prelude::*;
use qrcode::{Color as Module, EcLevel, QrCode};
use std::{cell::RefCell, f64::consts::PI, rc::Rc, time::Duration};

struct Theme {
    ground: &'static str,
    raised: &'static str,
    line: &'static str,
    ink: &'static str,
    soft: &'static str,
}

const LIGHT: Theme = Theme { ground: "#FFFFFF", raised: "#F3F2F0", line: "#DEDCD8", ink: "#1C1C1F", soft: "#62626A" };
const DARK: Theme = Theme { ground: "#1F1F23", raised: "#2E2E34", line: "#3D3D45", ink: "#F4F4F5", soft: "#A6A6AE" };

/// Whether the desktop is dark: what the desktop tells every app, or else its theme's name.
pub fn is_dark() -> bool {
    let asked = gio::bus_get_sync(gio::BusType::Session, None::<&gio::Cancellable>).ok().and_then(|bus| {
        bus.call_sync(
            Some("org.freedesktop.portal.Desktop"),
            "/org/freedesktop/portal/desktop",
            "org.freedesktop.portal.Settings",
            "Read",
            Some(&("org.freedesktop.appearance", "color-scheme").to_variant()),
            None,
            gio::DBusCallFlags::NONE,
            500,
            None::<&gio::Cancellable>,
        )
        .ok()
    });
    if let Some(answer) = asked {
        // A number wrapped in a variant, sometimes twice: 1 is dark, 2 is light.
        let mut value = answer.child_value(0);
        while let Some(inner) = value.as_variant() {
            value = inner;
        }
        if let Some(scheme) = value.get::<u32>() {
            return scheme == 1;
        }
    }
    if std::env::var("GTK_THEME").is_ok_and(|theme| theme.to_lowercase().contains("dark")) {
        return true;
    }
    gtk::Settings::default()
        .map(|settings| {
            settings.is_gtk_application_prefer_dark_theme()
                || settings.gtk_theme_name().is_some_and(|name| name.to_lowercase().contains("dark"))
        })
        .unwrap_or(false)
}

/// Wide enough for the code and its words side by side, and the same for the welcome.
const WIDTH: i32 = 700;

thread_local! {
    static STYLE: RefCell<Option<gtk::CssProvider>> = const { RefCell::new(None) };
}

pub struct PairWindow {
    pub window: gtk::Window,
    link: RefCell<Option<String>>,
    showing_welcome: RefCell<bool>,
}

impl PairWindow {
    pub fn new() -> Rc<Self> {
        let dark = is_dark();
        if let Some(settings) = gtk::Settings::default() {
            settings.set_gtk_application_prefer_dark_theme(dark);
        }
        let theme = if dark { DARK } else { LIGHT };
        let css = gtk::CssProvider::new();
        let _ = css.load_from_data(
            format!(
                "window.shoooot {{ background-color: {ground}; }}
                 .shoooot label {{ color: {ink}; }}
                 .shoooot .heading {{ font-size: 22px; font-weight: 700; }}
                 .shoooot .plain {{ font-size: 14px; }}
                 .shoooot .quiet {{ font-size: 13px; color: {soft}; }}
                 .shoooot .tip-title {{ font-size: 14px; font-weight: 700; }}
                 .shoooot .tip {{ font-size: 14px; color: {soft}; }}
                 .shoooot .code {{ background-color: #FFFFFF; border: 1px solid {line}; border-radius: 14px; padding: 4px; }}
                 .shoooot button.press {{ background-image: none; background-color: {raised}; color: {ink}; border: 1px solid {line};
                     border-radius: 9px; padding: 7px 15px; box-shadow: none; text-shadow: none; font-weight: 600; font-size: 13.5px; }}
                 .shoooot button.press label {{ color: {ink}; }}
                 .shoooot button.press:hover {{ background-color: shade({raised}, 0.96); }}
                 .shoooot button.press:active {{ background-color: shade({raised}, 0.9); }}
                 .shoooot button.main {{ background-color: {ink}; border-color: {ink}; padding: 8px 28px; }}
                 .shoooot button.main label {{ color: {ground}; }}
                 .shoooot button.main:hover {{ background-color: shade({ink}, {hover}); }}
                 .shoooot .key {{ background-color: {raised}; border: 1px solid {line}; border-bottom-width: 2px; border-radius: 5px;
                     padding: 0 7px; font-size: 12px; font-weight: 700; color: {ink}; }}
                 .shoooot checkbutton label {{ font-size: 13.5px; }}",
                ground = theme.ground,
                raised = theme.raised,
                line = theme.line,
                ink = theme.ink,
                soft = theme.soft,
                hover = if dark { 0.9 } else { 1.4 },
            )
            .as_bytes(),
        );
        let window = gtk::Window::new(gtk::WindowType::Toplevel);
        if let Some(screen) = WidgetExt::screen(&window) {
            STYLE.with(|style| {
                if let Some(old) = style.replace(Some(css.clone())) {
                    gtk::StyleContext::remove_provider_for_screen(&screen, &old);
                }
            });
            gtk::StyleContext::add_provider_for_screen(&screen, &css, gtk::STYLE_PROVIDER_PRIORITY_APPLICATION);
        }
        window.style_context().add_class("shoooot");
        window.set_title("Shoooot");
        window.set_icon_name(Some(desktop::APP_ID));
        window.set_size_request(WIDTH, -1);
        window.set_resizable(false);
        window.set_position(gtk::WindowPosition::Center);
        let pair = Rc::new(Self { window, link: RefCell::new(None), showing_welcome: RefCell::new(false) });
        pair.show_code();
        pair
    }

    pub fn present(&self) {
        self.window.show_all();
        self.window.present();
    }

    pub fn is_visible(&self) -> bool {
        self.window.is_visible()
    }

    pub fn is_welcoming(&self) -> bool {
        *self.showing_welcome.borrow()
    }

    fn replace(&self, content: &impl IsA<gtk::Widget>) {
        if let Some(old) = self.window.child() {
            self.window.remove(&old);
        }
        self.window.add(content);
        content.show_all();
        self.window.resize(WIDTH, 1);
    }

    /// Shows the code again, if what it says has changed.
    pub fn show_code(&self) {
        let link = app().pair_link();
        if *self.showing_welcome.borrow() || (*self.link.borrow() == link && self.window.child().is_some()) {
            return;
        }
        *self.link.borrow_mut() = link.clone();
        let Some(link) = link else {
            let column = column();
            column.add(&heading("No network"));
            column.add(&words("Connect this computer to the internet to pair your phone.", "plain"));
            self.replace(&column);
            return;
        };

        let code = QrCode::with_error_correction_level(link.as_bytes(), EcLevel::M).expect("a link fits in a QR code");
        let size = code.width();
        let modules: Vec<bool> = code.to_colors().into_iter().map(|module| module == Module::Dark).collect();
        let area = gtk::DrawingArea::new();
        area.set_size_request(224, 224);
        area.connect_draw(move |area, cr| {
            let side = area.allocated_width().min(area.allocated_height()) as f64;
            let quiet = 2.0;
            let cell = (side / (size as f64 + 2.0 * quiet)).floor().max(1.0);
            let offset = ((side - cell * size as f64) / 2.0).floor();
            cr.set_source_rgb(1.0, 1.0, 1.0);
            let _ = cr.paint();
            cr.set_source_rgb(0.0, 0.0, 0.0);
            for (i, &is_dark) in modules.iter().enumerate() {
                if is_dark {
                    cr.rectangle(offset + (i % size) as f64 * cell, offset + (i / size) as f64 * cell, cell, cell);
                }
            }
            let _ = cr.fill();
            glib::Propagation::Stop
        });
        // Always on white, or phones can't read it.
        let card = gtk::Box::new(gtk::Orientation::Vertical, 0);
        card.style_context().add_class("code");
        card.set_valign(gtk::Align::Start);
        card.add(&area);

        let side = gtk::Box::new(gtk::Orientation::Vertical, 0);
        side.set_margin_start(26);
        side.set_margin_top(2);
        side.add(&heading("Get it on your phone"));
        side.add(&spaced(words(
            "Use your phone's camera, then install the app from the page that opens. It comes already paired.",
            "plain",
        )));
        let reachable = app().status().is_reachable_from_afar;
        side.add(&spaced(words(
            &format!(
                "{} Keep the code to yourself: it's the key to your computer's printer.",
                if reachable {
                    "Works on any network, mobile data too."
                } else {
                    "This computer is offline, so put both on the same Wi-Fi, or this computer on your phone's hotspot."
                }
            ),
            "quiet",
        )));
        side.add(&waiting());
        let copy = button("Copy pairing link", false);
        copy.set_halign(gtk::Align::Start);
        copy.set_margin_top(16);
        copy.set_tooltip_text(Some("Opening this link on the phone also pairs it"));
        let address = link.clone();
        copy.connect_clicked(move |copy| {
            gtk::Clipboard::get(&gdk::SELECTION_CLIPBOARD).set_text(&address);
            copy.set_label("Copied");
        });
        side.add(&copy);

        let row = gtk::Box::new(gtk::Orientation::Horizontal, 0);
        row.set_margin_start(28);
        row.set_margin_end(28);
        row.set_margin_top(22);
        row.set_margin_bottom(28);
        row.add(&card);
        row.add(&side);
        self.replace(&row);
    }

    pub fn show_welcome(self: &Rc<Self>, phone: &str, send_keys: Option<String>, show_keys: Option<String>) {
        *self.showing_welcome.borrow_mut() = true;
        let column = column();
        let car = Car::new();
        let picture = gtk::DrawingArea::new();
        picture.set_size_request(240, 126);
        picture.set_halign(gtk::Align::Center);
        picture.set_margin_bottom(16);
        picture.connect_draw(move |area, cr| {
            car.draw(cr, 0.0, 0.0, area.scale_factor().max(1), 0.0, false);
            glib::Propagation::Stop
        });
        column.add(&picture);
        column.add(&heading(&format!("{phone} is paired")));
        column.add(&spaced(words("You won't need this window again. Here's all there is to it:", "quiet")));
        column.add(&tip("From your phone", Some("Share anything and tap Shoot it. The car brings it to the top right of your screen."), None, None));
        match send_keys {
            Some(keys) => column.add(&tip("To your phone", None, Some("Copy files or words, and press"), Some(&keys))),
            None => column.add(&tip("To your phone", Some("Copy files or words, click the Shoooot icon in your panel, and pick Send to phone."), None, None)),
        }
        let kept = "Things are kept for a day, or longer if you save them.";
        match show_keys {
            Some(keys) => column.add(&tip("The last 24 hours", Some(kept), Some("To see them again, press"), Some(&keys))),
            None => column.add(&tip("The last 24 hours", Some(kept), Some("To see them again, open Shoooot from your apps."), None)),
        }

        let bottom = gtk::Box::new(gtk::Orientation::Horizontal, 0);
        bottom.set_margin_top(22);
        let login = gtk::CheckButton::with_label("Open at login");
        login.set_active(desktop::starts_at_login());
        login.connect_toggled(|login| {
            if desktop::set_starts_at_login(login.is_active()).is_err() {
                login.set_active(desktop::starts_at_login());
            }
        });
        bottom.pack_start(&login, false, false, 0);
        let done = button("Done", true);
        let window = self.window.clone();
        done.connect_clicked(move |_| window.close());
        bottom.pack_end(&done, false, false, 0);
        column.add(&bottom);
        self.replace(&column);
        done.grab_focus();
        self.present();
    }

    /// Back to the code for next time.
    pub fn reset(self: &Rc<Self>) {
        *self.showing_welcome.borrow_mut() = false;
        *self.link.borrow_mut() = None;
        if let Some(old) = self.window.child() {
            self.window.remove(&old);
        }
        self.show_code();
    }
}

fn column() -> gtk::Box {
    let column = gtk::Box::new(gtk::Orientation::Vertical, 0);
    column.set_margin_start(30);
    column.set_margin_end(30);
    column.set_margin_top(24);
    column.set_margin_bottom(28);
    column
}

fn words(text: &str, class: &str) -> gtk::Label {
    let label = gtk::Label::new(Some(text));
    label.set_xalign(0.0);
    label.set_line_wrap(true);
    label.set_max_width_chars(44);
    label.style_context().add_class(class);
    label
}

fn heading(text: &str) -> gtk::Label {
    words(text, "heading")
}

fn spaced(label: gtk::Label) -> gtk::Label {
    label.set_margin_top(8);
    label
}

fn button(text: &str, is_main: bool) -> gtk::Button {
    let button = gtk::Button::with_label(text);
    button.style_context().add_class("press");
    if is_main {
        button.style_context().add_class("main");
    }
    button
}

/// Three dots that take turns, so it's clear that something is still to happen.
fn waiting() -> gtk::Box {
    let row = gtk::Box::new(gtk::Orientation::Horizontal, 0);
    row.set_margin_top(14);
    let dots = gtk::DrawingArea::new();
    dots.set_size_request(33, 16);
    dots.set_valign(gtk::Align::Center);
    let started = std::time::Instant::now();
    dots.connect_draw(move |_, cr| {
        let t = started.elapsed().as_secs_f64();
        for i in 0..3 {
            let phase = ((t - i as f64 * 0.18) / 0.55 * PI).sin().abs();
            let (r, g, b, _) = draw::SIGNAL;
            cr.set_source_rgba(r, g, b, 0.25 + 0.75 * phase);
            cr.arc(3.5 + i as f64 * 11.0, 8.0, 3.5, 0.0, 2.0 * PI);
            let _ = cr.fill();
        }
        glib::Propagation::Stop
    });
    let animated = gtk::Settings::default().is_none_or(|settings| settings.is_gtk_enable_animations());
    if animated {
        let weak = dots.downgrade();
        glib::timeout_add_local(Duration::from_millis(40), move || match weak.upgrade() {
            Some(dots) => {
                dots.queue_draw();
                glib::ControlFlow::Continue
            }
            None => glib::ControlFlow::Break,
        });
    }
    row.add(&dots);
    let label = words("Waiting for your phone", "quiet");
    label.set_margin_start(5);
    row.add(&label);
    row
}

/// A title, then some words, and a last line that ends with keys to press.
fn tip(title: &str, text: Option<&str>, last: Option<&str>, keys: Option<&str>) -> gtk::Box {
    let row = gtk::Box::new(gtk::Orientation::Horizontal, 0);
    row.set_margin_top(14);
    let name = words(title, "tip-title");
    name.set_size_request(150, -1);
    name.set_valign(gtk::Align::Start);
    row.add(&name);
    let right = gtk::Box::new(gtk::Orientation::Vertical, 2);
    if let Some(text) = text {
        let label = words(text, "tip");
        label.set_max_width_chars(52);
        right.add(&label);
    }
    if let Some(last) = last {
        let line = gtk::Box::new(gtk::Orientation::Horizontal, 6);
        line.add(&words(last, "tip"));
        if let Some(keys) = keys {
            let caps = gtk::Box::new(gtk::Orientation::Horizontal, 4);
            caps.set_valign(gtk::Align::Center);
            for key in keys.split('+') {
                let cap = gtk::Label::new(Some(key));
                cap.style_context().add_class("key");
                caps.add(&cap);
            }
            line.add(&caps);
        }
        right.add(&line);
    }
    row.add(&right);
    row
}
