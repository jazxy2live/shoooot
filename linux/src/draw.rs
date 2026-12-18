//! Shapes, words, little pictures and the car, drawn the same on every Linux desktop.

use cairo::Context;
use gdk::prelude::*;
use gdk_pixbuf::Pixbuf;
use std::{cell::RefCell, f64::consts::PI};

pub type Color = (f64, f64, f64, f64);

const fn rgb(r: u8, g: u8, b: u8) -> Color {
    (r as f64 / 255.0, g as f64 / 255.0, b as f64 / 255.0, 1.0)
}

pub const INK: Color = rgb(0x1C, 0x1C, 0x1F);
pub const ROAD: Color = rgb(0x29, 0x2B, 0x30);
pub const SIGNAL: Color = rgb(0xFF, 0x54, 0x21);
pub const PAPER: Color = rgb(0xFF, 0xFF, 0xFF);
pub const FAINT: Color = rgb(0x6A, 0x6A, 0x70);
pub const GLASS: Color = rgb(0xD9, 0xED, 0xFA);
pub const WHITE: Color = (1.0, 1.0, 1.0, 1.0);

pub fn with_alpha(color: Color, alpha: f64) -> Color {
    (color.0, color.1, color.2, color.3 * alpha)
}

pub fn paint(cr: &Context, color: Color) {
    cr.set_source_rgba(color.0, color.1, color.2, color.3);
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Rect {
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
}

impl Rect {
    pub const fn new(x: f64, y: f64, w: f64, h: f64) -> Self {
        Self { x, y, w, h }
    }
    pub fn contains(&self, x: f64, y: f64) -> bool {
        x >= self.x && x < self.x + self.w && y >= self.y && y < self.y + self.h
    }
    pub fn right(&self) -> f64 {
        self.x + self.w
    }
    pub fn bottom(&self) -> f64 {
        self.y + self.h
    }
    /// The part of this inside `x0..x1`.
    pub fn clip_x(&self, x0: f64, x1: f64) -> Option<Rect> {
        let (left, right) = (self.x.max(x0), self.right().min(x1));
        (right > left).then(|| Rect::new(left, self.y, right - left, self.h))
    }
}

pub fn rounded(cr: &Context, r: Rect, radius: f64) {
    rounded_corners(cr, r, [radius; 4]);
}

/// Top left, top right, bottom right, bottom left.
pub fn rounded_corners(cr: &Context, r: Rect, radii: [f64; 4]) {
    let limit = r.w.min(r.h) / 2.0;
    let [a, b, c, d] = radii.map(|radius| radius.min(limit));
    cr.new_sub_path();
    cr.arc(r.x + r.w - b, r.y + b, b, -PI / 2.0, 0.0);
    cr.arc(r.x + r.w - c, r.y + r.h - c, c, 0.0, PI / 2.0);
    cr.arc(r.x + d, r.y + r.h - d, d, PI / 2.0, PI);
    cr.arc(r.x + a, r.y + a, a, PI, 1.5 * PI);
    cr.close_path();
}

/// A soft shadow under something, a little lower down, like light from above.
pub fn shadow(cr: &Context, r: Rect, radius: f64, strength: f64) {
    for step in 1..=6 {
        let grow = step as f64;
        paint(cr, (0.0, 0.0, 0.0, 0.045 * strength));
        rounded(cr, Rect::new(r.x - grow / 2.0, r.y - grow / 2.0 + 2.0, r.w + grow, r.h + grow), radius + grow / 2.0);
        let _ = cr.fill();
    }
}

thread_local! {
    static FONT: RefCell<Option<String>> = const { RefCell::new(None) };
}

/// The desktop's own font family, so the words look at home.
fn family() -> String {
    FONT.with(|font| {
        font.borrow_mut()
            .get_or_insert_with(|| {
                gtk::Settings::default()
                    .and_then(|settings| settings.property::<Option<String>>("gtk-font-name"))
                    .map(|name| pango::FontDescription::from_string(&name))
                    .and_then(|description| description.family().map(|family| family.to_string()))
                    .unwrap_or_else(|| "Sans".into())
            })
            .clone()
    })
}

pub struct Words<'a> {
    pub text: &'a str,
    pub size: f64,
    pub bold: bool,
    pub mono: bool,
    pub width: Option<f64>,
    pub lines: i32,
    pub center: bool,
}

impl<'a> Words<'a> {
    pub fn new(text: &'a str, size: f64) -> Self {
        Self { text, size, bold: false, mono: false, width: None, lines: 1, center: false }
    }
    pub fn bold(mut self) -> Self {
        self.bold = true;
        self
    }
    pub fn mono(mut self) -> Self {
        self.mono = true;
        self
    }
    pub fn wrap(mut self, width: f64, lines: i32) -> Self {
        self.width = Some(width);
        self.lines = lines;
        self
    }
    pub fn center(mut self) -> Self {
        self.center = true;
        self
    }

    pub fn layout(&self, cr: &Context) -> pango::Layout {
        let layout = pangocairo::functions::create_layout(cr);
        let mut font = pango::FontDescription::new();
        let own = family();
        font.set_family(if self.mono { "Monospace" } else { &own });
        font.set_weight(if self.bold { pango::Weight::Semibold } else { pango::Weight::Normal });
        font.set_absolute_size(self.size * pango::SCALE as f64);
        layout.set_font_description(Some(&font));
        layout.set_text(self.text);
        if let Some(width) = self.width {
            layout.set_width((width * pango::SCALE as f64) as i32);
            layout.set_wrap(pango::WrapMode::WordChar);
            layout.set_height(-self.lines);
        }
        layout.set_ellipsize(pango::EllipsizeMode::End);
        if self.center {
            layout.set_alignment(pango::Alignment::Center);
        }
        layout
    }

    /// Width and height.
    pub fn measure(&self, cr: &Context) -> (f64, f64) {
        let (w, h) = self.layout(cr).pixel_size();
        (w as f64, h as f64)
    }

    pub fn draw(&self, cr: &Context, x: f64, y: f64, color: Color) -> (f64, f64) {
        let layout = self.layout(cr);
        paint(cr, color);
        cr.move_to(x, y);
        pangocairo::functions::show_layout(cr, &layout);
        let (w, h) = layout.pixel_size();
        (w as f64, h as f64)
    }
}

/// Little pictures for buttons, drawn in a 12 by 12 box at (x, y).
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Symbol {
    Away,
    Gear,
    Copy,
    Remove,
    Save,
    Open,
    Grip,
    Tick,
}

pub fn symbol(cr: &Context, symbol: Symbol, x: f64, y: f64, color: Color) {
    let _ = cr.save();
    cr.translate(x, y);
    paint(cr, color);
    cr.set_line_width(1.4);
    cr.set_line_cap(cairo::LineCap::Round);
    cr.set_line_join(cairo::LineJoin::Round);
    match symbol {
        Symbol::Away => {
            cr.move_to(4.0, 2.0);
            cr.line_to(8.5, 6.0);
            cr.line_to(4.0, 10.0);
            let _ = cr.stroke();
        }
        Symbol::Gear => {
            for tooth in 0..8 {
                let angle = tooth as f64 * PI / 4.0;
                cr.move_to(6.0 + 3.6 * angle.cos(), 6.0 + 3.6 * angle.sin());
                cr.line_to(6.0 + 5.6 * angle.cos(), 6.0 + 5.6 * angle.sin());
            }
            cr.set_line_width(2.0);
            let _ = cr.stroke();
            cr.set_line_width(1.5);
            cr.arc(6.0, 6.0, 3.6, 0.0, 2.0 * PI);
            let _ = cr.stroke();
            cr.arc(6.0, 6.0, 1.3, 0.0, 2.0 * PI);
            let _ = cr.fill();
        }
        Symbol::Copy => {
            rounded(cr, Rect::new(4.0, 1.5, 6.5, 7.5), 1.5);
            let _ = cr.stroke();
            cr.move_to(2.0, 4.5);
            cr.line_to(2.0, 9.5);
            cr.arc_negative(3.5, 9.5, 1.5, PI, PI / 2.0);
            cr.line_to(7.5, 11.0);
            let _ = cr.stroke();
        }
        Symbol::Remove => {
            cr.move_to(3.0, 3.0);
            cr.line_to(9.0, 9.0);
            cr.move_to(9.0, 3.0);
            cr.line_to(3.0, 9.0);
            let _ = cr.stroke();
        }
        Symbol::Save => {
            cr.move_to(6.0, 1.5);
            cr.line_to(6.0, 7.5);
            cr.move_to(3.5, 5.0);
            cr.line_to(6.0, 7.5);
            cr.line_to(8.5, 5.0);
            cr.move_to(2.0, 8.5);
            cr.line_to(2.0, 10.5);
            cr.line_to(10.0, 10.5);
            cr.line_to(10.0, 8.5);
            let _ = cr.stroke();
        }
        Symbol::Open => {
            cr.move_to(5.0, 2.0);
            cr.line_to(2.0, 2.0);
            cr.line_to(2.0, 10.0);
            cr.line_to(10.0, 10.0);
            cr.line_to(10.0, 7.0);
            cr.move_to(6.5, 1.5);
            cr.line_to(10.5, 1.5);
            cr.line_to(10.5, 5.5);
            cr.move_to(10.5, 1.5);
            cr.line_to(5.5, 6.5);
            let _ = cr.stroke();
        }
        Symbol::Grip => {
            for (dx, dy) in [(4.0, 2.5), (8.0, 2.5), (4.0, 6.0), (8.0, 6.0), (4.0, 9.5), (8.0, 9.5)] {
                cr.arc(dx, dy, 1.15, 0.0, 2.0 * PI);
                let _ = cr.fill();
            }
        }
        Symbol::Tick => {
            cr.set_line_width(1.6);
            cr.move_to(2.5, 6.5);
            cr.line_to(5.0, 9.0);
            cr.line_to(9.8, 3.2);
            let _ = cr.stroke();
        }
    }
    let _ = cr.restore();
}

/// The 911 and its printer, 240 by 126. Faces left; prints come out at the back.
pub struct Car {
    picture: Pixbuf,
    scaled: RefCell<Option<(i32, Pixbuf)>>,
}

pub const CAR_W: f64 = 240.0;
pub const CAR_H: f64 = 126.0;
const WHEELS: [(f64, f64, f64); 3] = [(24.5, 99.0, 27.0), (114.5, 99.0, 27.0), (196.0, 104.0, 22.0)];

impl Car {
    pub fn new() -> Self {
        let loader = gdk_pixbuf::PixbufLoader::new();
        loader.write(include_bytes!("../assets/car.png")).expect("the car is a PNG");
        loader.close().expect("the car is a PNG");
        Self { picture: loader.pixbuf().expect("the car is a PNG"), scaled: RefCell::new(None) }
    }

    /// Draws it at (x, y). `rolled` is how far it has rolled to the left, which turns the wheels.
    pub fn draw(&self, cr: &Context, x: f64, y: f64, scale: i32, rolled: f64, is_blinking: bool) {
        let _ = cr.save();
        cr.translate(x, y);
        let mut scaled = self.scaled.borrow_mut();
        if scaled.as_ref().is_none_or(|(at, _)| *at != scale) {
            let picture = self
                .picture
                .scale_simple((CAR_W as i32) * scale, (CAR_H as i32) * scale, gdk_pixbuf::InterpType::Hyper)
                .expect("there's memory for the car");
            *scaled = Some((scale, picture));
        }
        let (_, picture) = scaled.as_ref().expect("was just made");
        let _ = cr.save();
        cr.scale(1.0 / scale as f64, 1.0 / scale as f64);
        cr.set_source_pixbuf(picture, 0.0, 0.0);
        let _ = cr.paint();
        let _ = cr.restore();
        for (wx, wy, size) in WHEELS {
            wheel(cr, wx + size / 2.0, wy + size / 2.0, size, -rolled * 2.0 / size);
        }
        if is_blinking {
            // The window goes blank for a moment, with two thin lines for eyes.
            paint(cr, GLASS);
            cr.rectangle(77.0, 76.0, 14.0, 9.0);
            let _ = cr.fill();
            paint(cr, INK);
            for ex in [78.0, 86.0] {
                rounded(cr, Rect::new(ex, 80.0, 4.0, 1.5), 0.75);
                let _ = cr.fill();
            }
        }
        let _ = cr.restore();
    }
}

fn wheel(cr: &Context, cx: f64, cy: f64, size: f64, angle: f64) {
    let _ = cr.save();
    cr.translate(cx, cy);
    cr.rotate(angle);
    let silver = rgb(0xDB, 0xDB, 0xDB);
    paint(cr, INK);
    cr.arc(0.0, 0.0, size / 2.0, 0.0, 2.0 * PI);
    let _ = cr.fill();
    paint(cr, rgb(0xD1, 0xD1, 0xD1));
    cr.set_line_width(size * 0.05);
    cr.arc(0.0, 0.0, size * 0.36 - size * 0.025, 0.0, 2.0 * PI);
    let _ = cr.stroke();
    paint(cr, silver);
    for petal in 0..5 {
        let _ = cr.save();
        cr.rotate(petal as f64 * 2.0 * PI / 5.0);
        cr.translate(0.0, -size * 0.19);
        cr.scale(size * 0.085, size * 0.15);
        cr.arc(0.0, 0.0, 1.0, 0.0, 2.0 * PI);
        let _ = cr.restore();
        let _ = cr.fill();
    }
    cr.arc(0.0, 0.0, size * 0.1, 0.0, 2.0 * PI);
    let _ = cr.fill();
    paint(cr, INK);
    cr.arc(0.0, 0.0, size * 0.045, 0.0, 2.0 * PI);
    let _ = cr.fill();
    let _ = cr.restore();
}

/// Paper torn off along the bottom.
pub fn torn(cr: &Context, r: Rect) {
    let teeth = (r.w / 8.0).round().max(1.0) as i32;
    let step = r.w / teeth as f64;
    cr.move_to(r.x, r.y);
    cr.line_to(r.right(), r.y);
    cr.line_to(r.right(), r.bottom());
    for i in 0..teeth {
        cr.line_to(r.right() - (i as f64 + 0.5) * step, r.bottom() - 4.0);
        cr.line_to(r.right() - (i as f64 + 1.0) * step, r.bottom());
    }
    cr.close_path();
}

/// Draws a picture to fill a box, cut to fit, from its top.
pub fn cover(cr: &Context, picture: &Pixbuf, r: Rect) {
    let (pw, ph) = (picture.width() as f64, picture.height() as f64);
    let scale = (r.w / pw).max(r.h / ph);
    let _ = cr.save();
    cr.rectangle(r.x, r.y, r.w, r.h);
    cr.clip();
    cr.translate(r.x + (r.w - pw * scale) / 2.0, r.y);
    cr.scale(scale, scale);
    cr.set_source_pixbuf(picture, 0.0, 0.0);
    cr.source().set_filter(cairo::Filter::Good);
    let _ = cr.paint();
    let _ = cr.restore();
}
