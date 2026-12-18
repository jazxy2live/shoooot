//! The road at the top right of the screen, the car on it, and what it has printed. The car comes when
//! something arrives or when it's called, and goes home again when it's done.

use crate::{
    app,
    draw::{self, CAR_H, CAR_W, Car, Rect, Symbol, Words, paint, rounded, rounded_corners, shadow},
    parcel::{self, Thing},
    shelf::{Item, Meta, Shelf, now_ms},
};
use gdk::prelude::*;
use gdk_pixbuf::Pixbuf;
use gtk::prelude::*;
use std::{
    cell::{Cell, RefCell},
    collections::VecDeque,
    future::Future,
    path::PathBuf,
    rc::Rc,
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

const ROAD_H: f64 = 30.0;
const GAP: f64 = 8.0;
const EDGE: f64 = 14.0;
const TOP: f64 = 12.0;
const HEIGHT: f64 = TOP + CAR_H + ROAD_H + 14.0;
const CARD_H: f64 = 124.0;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Mode {
    Hidden,
    Arrivals,
    Everything,
    Catching,
}

#[derive(Clone, Copy, PartialEq, Debug)]
enum Ease {
    Out,
    In,
    InCubic,
    Linear,
}

/// A number on its way from one value to another.
#[derive(Clone, Copy, Debug)]
struct Tween {
    from: f64,
    to: f64,
    start: Instant,
    seconds: f64,
    ease: Ease,
}

impl Tween {
    fn still(value: f64) -> Self {
        Self { from: value, to: value, start: Instant::now(), seconds: 0.0, ease: Ease::Linear }
    }
    fn go(from: f64, to: f64, seconds: f64, ease: Ease) -> Self {
        Self { from, to, start: Instant::now(), seconds, ease }
    }
    fn progress(&self, now: Instant) -> f64 {
        if self.seconds <= 0.0 { 1.0 } else { (now.duration_since(self.start).as_secs_f64() / self.seconds).clamp(0.0, 1.0) }
    }
    fn value(&self, now: Instant) -> f64 {
        let t = self.progress(now);
        let eased = match self.ease {
            Ease::Out => 1.0 - (1.0 - t) * (1.0 - t),
            Ease::In => t * t,
            Ease::InCubic => t * t * t,
            Ease::Linear => t,
        };
        self.from + (self.to - self.from) * eased
    }
    /// Still moving, or only just stopped, so the last step gets drawn too.
    fn is_moving(&self, now: Instant) -> bool {
        now.duration_since(self.start).as_secs_f64() < self.seconds + 0.05
    }
}

struct Card {
    item: Item,
    path: PathBuf,
    width: f64,
    height: f64,
    frame: Tween,
    is_picked: bool,
    picture: Option<Pixbuf>,
    icon: Option<Pixbuf>,
    copied_until: Option<Instant>,
}

/// The first web address in a note. Many apps share a link with a few words around it.
pub fn link_in(meta: &Meta) -> Option<String> {
    let text = meta.text.as_deref()?;
    match meta.kind.as_str() {
        "link" => Some(text.trim().to_string()),
        "text" => {
            let start = text.find("https://").or_else(|| text.find("http://"))?;
            let link: String = text[start..].chars().take_while(|c| !c.is_whitespace() && !"<>\"".contains(*c)).collect();
            let link = link.trim_end_matches(['.', ',', ')', '!', '?']).to_string();
            (link.len() > "https://".len()).then_some(link)
        }
        _ => None,
    }
}

impl Card {
    fn new(item: Item, path: PathBuf, scale: i32) -> Self {
        let meta = &item.meta;
        let picture = if meta.kind == "image" { load_picture(&path, 300 * scale) } else { None };
        let width = match meta.kind.as_str() {
            "image" => match &picture {
                Some(p) => (CARD_H * p.width() as f64 / p.height() as f64).round().clamp(58.0, 230.0),
                None => 76.0,
            },
            "file" => 108.0,
            _ => 190.0,
        };
        let icon = if meta.has_file() && picture.is_none() { icon_for(&path, 36 * scale) } else { None };
        let height = if meta.kind == "link" { 112.0 } else { CARD_H };
        Self { item, path, width, height, frame: Tween::still(0.0), is_picked: false, picture, icon, copied_until: None }
    }
}

/// A picture at about the given height, the right way up. None if it can't be read.
fn load_picture(path: &std::path::Path, height: i32) -> Option<Pixbuf> {
    let picture = Pixbuf::from_file_at_scale(path, -1, height, true).ok()?;
    Some(picture.apply_embedded_orientation().unwrap_or(picture))
}

fn icon_for(path: &std::path::Path, size: i32) -> Option<Pixbuf> {
    let (kind, _) = gio::content_type_guess(Some(path), &[]);
    let icon = gio::content_type_get_icon(&kind);
    let theme = gtk::IconTheme::default()?;
    theme.lookup_by_gicon(&icon, size, gtk::IconLookupFlags::FORCE_SIZE)?.load_icon().ok()
}

#[derive(Clone, Copy, PartialEq, Debug)]
enum Hit {
    Car,
    Away,
    Settings,
    SendCopied,
    Handle,
    Card(usize),
    Button(usize, Action),
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Action {
    Copy,
    Remove,
    Save,
    Open,
}

struct State {
    mode: Mode,
    cards: Vec<Card>,
    queue: VecDeque<String>,
    slide: Tween,
    width: f64,
    scale: i32,
    bubble: Option<String>,
    is_waiting: bool,
    has_dust: bool,
    is_road_hidden: bool,
    is_printing: bool,
    was_used: bool,
    is_sending: bool,
    is_dragging: bool,
    is_mouse_over: bool,
    quiet: f64,
    patience: Option<glib::SourceId>,
    rolls: u32,
    carried: usize,
    hover: Option<Hit>,
    pressed: Option<(Hit, f64, f64)>,
    scroll: f64,
    hits: Vec<(Rect, Hit)>,
    shape: Vec<Rect>,
    is_blinking: bool,
    dragged: Vec<String>,
    drag_failed: bool,
    // What was copied, counted, so that each copy is sent once.
    copies: u64,
    copied_at: Option<Instant>,
    last_copy_sent: u64,
    own_copy: u64,
    is_own_copy_coming: bool,
}

pub struct Road {
    window: gtk::Window,
    area: gtk::DrawingArea,
    shelf: Arc<Mutex<Shelf>>,
    car: Car,
    state: RefCell<State>,
    is_x11: bool,
    is_composited: Cell<bool>,
    ticking: RefCell<Option<gtk::TickCallbackId>>,
}

fn spawn(work: impl Future<Output = ()> + 'static) {
    glib::MainContext::default().spawn_local(work);
}

async fn wait(seconds: f64) {
    glib::timeout_future(Duration::from_secs_f64(seconds.max(0.0))).await;
}

fn clipboard() -> gtk::Clipboard {
    gtk::Clipboard::get(&gdk::SELECTION_CLIPBOARD)
}

impl Road {
    pub fn new(shelf: Arc<Mutex<Shelf>>) -> Rc<Self> {
        let is_x11 = gdk::Display::default().is_some_and(|display| display.type_().name().contains("X11"));
        // On X11 it floats above everything, where it's put, and never takes the keyboard.
        let window = gtk::Window::new(if is_x11 { gtk::WindowType::Popup } else { gtk::WindowType::Toplevel });
        window.set_title("Shoooot");
        window.set_decorated(false);
        window.set_resizable(false);
        window.set_skip_taskbar_hint(true);
        window.set_skip_pager_hint(true);
        window.set_keep_above(true);
        window.set_accept_focus(false);
        window.set_focus_on_map(false);
        window.set_type_hint(gdk::WindowTypeHint::Notification);
        window.set_app_paintable(true);
        if let Some(visual) = WidgetExt::screen(&window).and_then(|screen| screen.rgba_visual()) {
            window.set_visual(Some(&visual));
        }
        let area = gtk::DrawingArea::new();
        area.add_events(
            gdk::EventMask::POINTER_MOTION_MASK
                | gdk::EventMask::BUTTON_PRESS_MASK
                | gdk::EventMask::BUTTON_RELEASE_MASK
                | gdk::EventMask::SCROLL_MASK
                | gdk::EventMask::SMOOTH_SCROLL_MASK
                | gdk::EventMask::ENTER_NOTIFY_MASK
                | gdk::EventMask::LEAVE_NOTIFY_MASK,
        );
        area.set_has_tooltip(true);
        window.add(&area);

        let road = Rc::new(Self {
            window,
            area,
            shelf,
            car: Car::new(),
            state: RefCell::new(State {
                mode: Mode::Hidden,
                cards: Vec::new(),
                queue: VecDeque::new(),
                slide: Tween::still(0.0),
                width: 800.0,
                scale: 1,
                bubble: None,
                is_waiting: false,
                has_dust: false,
                is_road_hidden: false,
                is_printing: false,
                was_used: false,
                is_sending: false,
                is_dragging: false,
                is_mouse_over: false,
                quiet: 0.0,
                patience: None,
                rolls: 0,
                carried: 0,
                hover: None,
                pressed: None,
                scroll: 0.0,
                hits: Vec::new(),
                shape: Vec::new(),
                is_blinking: false,
                dragged: Vec::new(),
                drag_failed: false,
                copies: 1,
                copied_at: None,
                last_copy_sent: 0,
                own_copy: 0,
                is_own_copy_coming: false,
            }),
            is_x11,
            is_composited: Cell::new(true),
            ticking: RefCell::new(None),
        });
        road.connect();
        road
    }

    fn connect(self: &Rc<Self>) {
        let road = Rc::downgrade(self);
        self.area.connect_draw(move |area, cr| {
            if let Some(road) = road.upgrade() {
                road.draw(area, cr);
            }
            glib::Propagation::Stop
        });
        // Every few seconds the car blinks.
        let road = Rc::downgrade(self);
        glib::timeout_add_local(Duration::from_millis(3600), move || {
            let Some(road) = road.upgrade() else { return glib::ControlFlow::Break };
            if road.window.is_visible() {
                road.state.borrow_mut().is_blinking = true;
                road.area.queue_draw();
                let road = Rc::downgrade(&road);
                glib::timeout_add_local_once(Duration::from_millis(140), move || {
                    if let Some(road) = road.upgrade() {
                        road.state.borrow_mut().is_blinking = false;
                        road.area.queue_draw();
                    }
                });
            }
            glib::ControlFlow::Continue
        });

        let road = Rc::downgrade(self);
        self.area.connect_motion_notify_event(move |area, event| {
            if let Some(road) = road.upgrade() {
                road.moved(area, event);
            }
            glib::Propagation::Stop
        });
        let road = Rc::downgrade(self);
        self.area.connect_button_press_event(move |_, event| {
            if let Some(road) = road.upgrade() {
                road.pressed(event);
            }
            glib::Propagation::Stop
        });
        let road = Rc::downgrade(self);
        self.area.connect_button_release_event(move |_, event| {
            if let Some(road) = road.upgrade() {
                road.released(event);
            }
            glib::Propagation::Stop
        });
        let road = Rc::downgrade(self);
        self.area.connect_scroll_event(move |area, event| {
            if let Some(road) = road.upgrade() {
                let (dx, dy) = event.delta();
                let step = match event.direction() {
                    gdk::ScrollDirection::Up | gdk::ScrollDirection::Left => -60.0,
                    gdk::ScrollDirection::Down | gdk::ScrollDirection::Right => 60.0,
                    _ => (dx + dy) * 40.0,
                };
                road.state.borrow_mut().scroll += step;
                area.queue_draw();
            }
            glib::Propagation::Stop
        });
        let road = Rc::downgrade(self);
        self.area.connect_enter_notify_event(move |_, _| {
            if let Some(road) = road.upgrade() {
                let mut state = road.state.borrow_mut();
                state.is_mouse_over = true;
                state.quiet = 0.0;
            }
            glib::Propagation::Proceed
        });
        let road = Rc::downgrade(self);
        self.area.connect_leave_notify_event(move |area, _| {
            if let Some(road) = road.upgrade() {
                let mut state = road.state.borrow_mut();
                state.is_mouse_over = false;
                state.hover = None;
                area.queue_draw();
            }
            glib::Propagation::Proceed
        });
        let road = Rc::downgrade(self);
        self.area.connect_query_tooltip(move |_, x, y, _, tooltip| {
            let Some(road) = road.upgrade() else { return false };
            let state = road.state.borrow();
            let Some((rect, hit)) = state.hits.iter().find(|(rect, _)| rect.contains(x as f64, y as f64)) else { return false };
            let words = match hit {
                Hit::Car => "Drag me to take everything".to_string(),
                Hit::Away => "Put away".to_string(),
                Hit::Settings => "Settings".to_string(),
                Hit::Handle => "Drag this to where you want them".to_string(),
                Hit::Button(_, Action::Copy) => "Copy".to_string(),
                Hit::Button(_, Action::Remove) => "Remove".to_string(),
                Hit::Button(_, Action::Save) => "Save to Downloads, so it isn't deleted after 24 hours".to_string(),
                Hit::Card(i) if state.cards.get(*i).is_some_and(|card| card.item.meta.has_file()) => state.cards[*i].item.meta.name.clone(),
                _ => return false,
            };
            tooltip.set_text(Some(&words));
            tooltip.set_tip_area(&gdk::Rectangle::new(rect.x as i32, rect.y as i32, rect.w as i32, rect.h as i32));
            true
        });

        // Carried away by dragging.
        let road = Rc::downgrade(self);
        self.area.connect_drag_begin(move |_, context| {
            if let Some(road) = road.upgrade() {
                let state = road.state.borrow();
                let first = state.dragged.first().and_then(|id| state.cards.iter().find(|card| &card.item.id == id));
                if let Some(picture) = first.and_then(|card| card.picture.as_ref())
                    && let Some(small) = picture.scale_simple(
                        (72.0 * picture.width() as f64 / picture.height() as f64).max(24.0) as i32,
                        72,
                        gdk_pixbuf::InterpType::Bilinear,
                    )
                {
                    context.drag_set_icon_pixbuf(&small, small.width() / 2, small.height() / 2);
                }
            }
        });
        let road = Rc::downgrade(self);
        self.area.connect_drag_data_get(move |_, _, data, info, _| {
            let Some(road) = road.upgrade() else { return };
            let state = road.state.borrow();
            let taken: Vec<&Card> = state.cards.iter().filter(|card| state.dragged.contains(&card.item.id)).collect();
            if info == 0 {
                let uris: Vec<String> = taken
                    .iter()
                    .filter(|card| card.item.meta.has_file())
                    .filter_map(|card| glib::filename_to_uri(&card.path, None).ok().map(|uri| uri.to_string()))
                    .collect();
                let uris: Vec<&str> = uris.iter().map(String::as_str).collect();
                data.set_uris(&uris);
            } else {
                let words: Vec<String> = taken.iter().filter_map(|card| card.item.meta.text.clone()).collect();
                data.set_text(&words.join("\n"));
            }
        });
        let road = Rc::downgrade(self);
        self.area.connect_drag_failed(move |_, _, _| {
            if let Some(road) = road.upgrade() {
                road.state.borrow_mut().drag_failed = true;
            }
            glib::Propagation::Proceed
        });
        let road = Rc::downgrade(self);
        self.area.connect_drag_end(move |_, _| {
            let Some(road) = road.upgrade() else { return };
            let failed = {
                let mut state = road.state.borrow_mut();
                state.is_dragging = false;
                state.drag_failed
            };
            if !failed {
                for card in road.state.borrow_mut().cards.iter_mut() {
                    card.is_picked = false;
                }
                road.used();
            }
            road.area.queue_draw();
        });

        // Things dropped on it go to the phone.
        let targets = [
            gtk::TargetEntry::new("text/uri-list", gtk::TargetFlags::OTHER_APP, 0),
            gtk::TargetEntry::new("image/png", gtk::TargetFlags::OTHER_APP, 2),
            gtk::TargetEntry::new("UTF8_STRING", gtk::TargetFlags::OTHER_APP, 1),
            gtk::TargetEntry::new("text/plain;charset=utf-8", gtk::TargetFlags::OTHER_APP, 1),
            gtk::TargetEntry::new("text/plain", gtk::TargetFlags::OTHER_APP, 1),
        ];
        self.area.drag_dest_set(gtk::DestDefaults::MOTION | gtk::DestDefaults::DROP, &targets, gdk::DragAction::COPY);
        let road = Rc::downgrade(self);
        self.area.connect_drag_motion(move |_, _, _, _, _| {
            if let Some(road) = road.upgrade() {
                let (is_ours, is_busy) = {
                    let mut state = road.state.borrow_mut();
                    state.quiet = 0.0;
                    (state.is_dragging, state.is_waiting || state.is_sending)
                };
                if !is_ours && !is_busy {
                    road.say(Some("Drop it on me"));
                }
            }
            false
        });
        let road = Rc::downgrade(self);
        self.area.connect_drag_leave(move |_, _, _| {
            if let Some(road) = road.upgrade() {
                let is_busy = {
                    let state = road.state.borrow();
                    state.is_dragging || state.is_waiting || state.is_sending
                };
                if !is_busy {
                    road.say(None);
                }
            }
        });
        let road = Rc::downgrade(self);
        self.area.connect_drag_data_received(move |_, _, _, _, data, _, _| {
            let Some(road) = road.upgrade() else { return };
            // Its own prints are on their way out, not in.
            if road.state.borrow().is_dragging {
                return;
            }
            let things = parcel::from_drop(data);
            let road = road.clone();
            spawn(async move { road.send(things, false).await });
        });

        // Counts copies, to know what was copied when, and which were its own.
        let road = Rc::downgrade(self);
        clipboard().connect_local("owner-change", false, move |_| {
            if let Some(road) = road.upgrade() {
                let mut state = road.state.borrow_mut();
                state.copies += 1;
                if state.is_own_copy_coming {
                    state.is_own_copy_coming = false;
                    state.own_copy = state.copies;
                } else {
                    state.copied_at = Some(Instant::now());
                }
            }
            None
        });
    }

    /// Draws a frame for every screen refresh while something is moving.
    fn animate(self: &Rc<Self>) {
        self.area.queue_draw();
        if self.ticking.borrow().is_some() {
            return;
        }
        let road = Rc::downgrade(self);
        let id = self.area.add_tick_callback(move |area, _| {
            let Some(road) = road.upgrade() else { return glib::ControlFlow::Break };
            let now = Instant::now();
            let is_moving = {
                let state = road.state.borrow();
                state.slide.is_moving(now) || state.cards.iter().any(|card| card.frame.is_moving(now))
            };
            area.queue_draw();
            if is_moving {
                glib::ControlFlow::Continue
            } else {
                road.ticking.borrow_mut().take();
                glib::ControlFlow::Break
            }
        });
        *self.ticking.borrow_mut() = Some(id);
    }

    // Drawing

    fn draw(&self, area: &gtk::DrawingArea, cr: &cairo::Context) {
        let now = Instant::now();
        let scale = area.scale_factor().max(1);
        let mut state = self.state.borrow_mut();
        state.scale = scale;
        cr.set_operator(cairo::Operator::Source);
        cr.set_source_rgba(0.0, 0.0, 0.0, 0.0);
        let _ = cr.paint();
        cr.set_operator(cairo::Operator::Over);

        let width = state.width;
        let frames: Vec<f64> = state.cards.iter().map(|card| card.frame.value(now)).collect();
        let total: f64 = frames.iter().sum();
        let room = (width - CAR_W - 20.0 - EDGE).max(0.0);
        let prints = total.min(room);
        state.scroll = state.scroll.clamp(0.0, (total - room).max(0.0));
        let slide = state.slide.value(now);
        let convoy_w = CAR_W + prints + EDGE;
        let x = width - convoy_w + slide;
        // What the pointer can touch, topmost first: buttons on prints, prints, then the rest.
        let mut buttons = Vec::new();
        let mut prints_hit = Vec::new();
        let mut hits = Vec::new();
        let mut shape = Vec::new();

        let car = Rect::new(x, TOP, CAR_W, CAR_H);
        let road = Rect::new(x + 6.0, TOP + CAR_H, convoy_w - 6.0, ROAD_H);
        let lane_y = road.y + ROAD_H / 2.0;

        // Speed lines, when it speeds away to the phone.
        if state.has_dust {
            for (i, length) in [70.0, 110.0, 54.0].into_iter().enumerate() {
                let bar = Rect::new(x + CAR_W + 6.0, 86.0 + i as f64 * 18.0, length, 5.0);
                let gradient = cairo::LinearGradient::new(bar.x, 0.0, bar.right(), 0.0);
                gradient.add_color_stop_rgba(0.0, 1.0, 1.0, 1.0, 0.94);
                gradient.add_color_stop_rgba(1.0, 1.0, 1.0, 1.0, 0.0);
                let _ = cr.set_source(&gradient);
                rounded(cr, bar, 2.5);
                let _ = cr.fill();
            }
        }

        if !state.is_road_hidden {
            paint(cr, draw::ROAD);
            rounded_corners(cr, road, [8.0, 0.0, 0.0, 8.0]);
            let _ = cr.fill();
            shape.push(road);

            // On the road under the car: away, settings, and sending what was copied.
            for (i, (symbol, hit)) in [(Symbol::Away, Hit::Away), (Symbol::Gear, Hit::Settings)].into_iter().enumerate() {
                let button = Rect::new(x + 14.0 + i as f64 * 28.0, road.y, 28.0, ROAD_H);
                let alpha = if state.hover == Some(hit) { 1.0 } else { 0.8 };
                draw::symbol(cr, symbol, button.x + 8.0, lane_y - 6.0, draw::with_alpha(draw::WHITE, alpha));
                hits.push((button, hit));
            }
            if state.is_waiting {
                let pill = pill_size(cr, "Send what I copied", true);
                let at = Rect::new(x + CAR_W - 8.0 - pill, lane_y - 10.5, pill, 21.0);
                draw_pill(cr, at, "Send what I copied", Some(Symbol::Copy), draw::PAPER, draw::INK, state.hover == Some(Hit::SendCopied));
                hits.push((at, Hit::SendCopied));
            }

            // On the road under the prints: dragging them all, and how old they are.
            if !state.cards.is_empty() {
                let mut label_x = x + CAR_W + GAP;
                let picked = state.cards.iter().filter(|card| card.is_picked).count();
                if state.cards.len() > 1 {
                    let words = if picked > 0 { format!("Drag {picked} picked") } else { format!("Drag all {}", state.cards.len()) };
                    let w = pill_size(cr, &words, true);
                    let at = Rect::new(label_x, lane_y - 10.5, w, 21.0);
                    let (back, fore) = if picked > 0 { (draw::SIGNAL, draw::WHITE) } else { (draw::PAPER, draw::INK) };
                    draw_pill(cr, at, &words, Some(Symbol::Grip), back, fore, state.hover == Some(Hit::Handle));
                    hits.push((at, Hit::Handle));
                    label_x = at.right() + 6.0;
                } else {
                    label_x += 2.0;
                }
                let minutes = (now_ms().saturating_sub(state.cards[0].item.arrived_at)) / 60_000;
                let age = if minutes < 1 { "now".to_string() } else if minutes < 60 { format!("{minutes}m ago") } else { format!("{}h ago", minutes / 60) };
                let words = Words::new(&age, 11.0);
                let (_, h) = words.measure(cr);
                words.draw(cr, label_x, lane_y - h / 2.0, draw::with_alpha(draw::WHITE, 0.6));
            }
        }

        // The prints, newest next to the car. Each stays still as the car drives away from it.
        let (left, right) = (x + CAR_W, x + CAR_W + prints);
        let mut frame_x = left - state.scroll;
        for (i, card) in state.cards.iter().enumerate() {
            let frame = Rect::new(frame_x, TOP, frames[i], CAR_H);
            frame_x += frames[i];
            let Some(visible) = frame.clip_x(left, right) else { continue };
            let face = Rect::new(frame.right() - card.width, TOP + CAR_H - card.height, card.width, card.height);
            let _ = cr.save();
            cr.rectangle(visible.x, 0.0, visible.w, TOP + CAR_H);
            cr.clip();
            let is_hovered = matches!(state.hover, Some(Hit::Card(n)) | Some(Hit::Button(n, _)) if n == i);
            draw_card(cr, card, face, is_hovered, state.hover, i, &mut buttons, now);
            let _ = cr.restore();
            if let Some(seen) = face.clip_x(visible.x, visible.right()) {
                shape.push(seen);
                prints_hit.push((seen, Hit::Card(i)));
            }
        }
        buttons.retain(|(rect, _): &(Rect, Hit)| rect.clip_x(left, right).is_some());

        self.car.draw(cr, x, TOP, scale, -x, state.is_blinking);
        hits.push((car, Hit::Car));
        shape.push(car);

        if let Some(words) = &state.bubble {
            let text = Words::new(words, 12.5).bold().wrap(154.0, 4);
            let (w, h) = text.measure(cr);
            let bubble = Rect::new(x + 2.0, TOP + CAR_H - 72.0 - (h + 13.0), w + 22.0, h + 13.0);
            shadow(cr, bubble, 12.0, 1.0);
            paint(cr, draw::PAPER);
            rounded(cr, bubble, 12.0);
            let _ = cr.fill();
            text.draw(cr, bubble.x + 11.0, bubble.y + 6.0, draw::INK);
        }

        state.hits = buttons.into_iter().chain(prints_hit).chain(hits).collect();
        if state.shape != shape {
            state.shape = shape.clone();
            drop(state);
            self.reshape(&shape);
        }
    }

    /// Clicks and drops go through wherever nothing is drawn.
    fn reshape(&self, shape: &[Rect]) {
        let region = cairo::Region::create();
        for rect in shape {
            let _ = region.union_rectangle(&cairo::RectangleInt::new(
                rect.x.floor() as i32,
                rect.y.floor() as i32,
                rect.w.ceil() as i32 + 1,
                rect.h.ceil() as i32 + 1,
            ));
        }
        self.window.input_shape_combine_region(Some(&region));
        // Without a compositor there's no see-through, so the window takes the shape of what's in it.
        if !self.is_composited.get() {
            self.window.shape_combine_region(Some(&region));
        }
    }

    // Pointer

    fn hit_at(&self, x: f64, y: f64) -> Option<Hit> {
        self.state.borrow().hits.iter().find(|(rect, _)| rect.contains(x, y)).map(|(_, hit)| *hit)
    }

    fn moved(self: &Rc<Self>, area: &gtk::DrawingArea, event: &gdk::EventMotion) {
        let (x, y) = event.position();
        let hover = self.hit_at(x, y);
        let start = {
            let mut state = self.state.borrow_mut();
            state.quiet = 0.0;
            state.is_mouse_over = true;
            if state.hover != hover {
                state.hover = hover;
                area.queue_draw();
            }
            match state.pressed {
                Some((hit, px, py)) if event.state().contains(gdk::ModifierType::BUTTON1_MASK) && ((x - px).abs() >= 5.0 || (y - py).abs() >= 5.0) => {
                    state.pressed = None;
                    Some(hit)
                }
                _ => None,
            }
        };
        let cursor = match hover {
            Some(Hit::Card(i)) if self.state.borrow().cards.get(i).is_some_and(|card| !card.item.meta.has_file()) => "pointer",
            Some(Hit::Card(_)) | Some(Hit::Car) | None => "default",
            Some(Hit::Handle) => "grab",
            _ => "pointer",
        };
        if let Some(window) = area.window() {
            window.set_cursor(gdk::Cursor::from_name(&area.display(), cursor).as_ref());
        }
        let Some(hit) = start else { return };
        let taken = {
            let state = self.state.borrow();
            let picked: Vec<String> = state.cards.iter().filter(|card| card.is_picked).map(|card| card.item.id.clone()).collect();
            match hit {
                Hit::Card(i) | Hit::Button(i, _) if !state.cards.get(i).is_some_and(|card| card.is_picked) => {
                    state.cards.get(i).map(|card| vec![card.item.id.clone()]).unwrap_or_default()
                }
                _ if !picked.is_empty() => picked,
                _ => state.cards.iter().map(|card| card.item.id.clone()).collect(),
            }
        };
        self.drag_out(taken, event);
    }

    fn drag_out(self: &Rc<Self>, taken: Vec<String>, event: &gdk::EventMotion) {
        let (has_files, has_words) = {
            let state = self.state.borrow();
            let taken: Vec<&Card> = state.cards.iter().filter(|card| taken.contains(&card.item.id) && card.item.is_ready).collect();
            (taken.iter().any(|card| card.item.meta.has_file()), taken.iter().any(|card| !card.item.meta.has_file()))
        };
        if !has_files && !has_words {
            return;
        }
        let targets = gtk::TargetList::new(&[]);
        if has_files {
            targets.add(&gdk::Atom::intern("text/uri-list"), 0, 0);
        } else {
            targets.add_text_targets(1);
        }
        {
            let mut state = self.state.borrow_mut();
            state.dragged = taken;
            state.is_dragging = true;
            state.drag_failed = false;
        }
        let (x, y) = event.position();
        let started = self.area.drag_begin_with_coordinates(&targets, gdk::DragAction::COPY, 1, Some(&**event), x as i32, y as i32);
        if started.is_none() {
            self.state.borrow_mut().is_dragging = false;
        }
    }

    fn pressed(self: &Rc<Self>, event: &gdk::EventButton) {
        let (x, y) = event.position();
        let hit = self.hit_at(x, y);
        if event.button() == 3 {
            self.open_menu();
            return;
        }
        if event.button() != 1 || event.event_type() != gdk::EventType::ButtonPress {
            return;
        }
        self.state.borrow_mut().pressed = hit.map(|hit| (hit, x, y));
    }

    fn released(self: &Rc<Self>, event: &gdk::EventButton) {
        if event.button() != 1 {
            return;
        }
        let (x, y) = event.position();
        let Some((hit, ..)) = self.state.borrow_mut().pressed.take() else { return };
        if self.hit_at(x, y) != Some(hit) {
            return;
        }
        match hit {
            Hit::Away => self.away(),
            Hit::Settings => self.open_menu(),
            Hit::SendCopied => self.send_copied(),
            Hit::Car | Hit::Handle => {}
            Hit::Button(i, action) => self.act(i, action),
            Hit::Card(i) => {
                let kind = self.state.borrow().cards.get(i).map(|card| card.item.meta.kind.clone());
                // Links are for opening and words for copying. Pictures and files are for dragging, so a click picks them.
                match kind.as_deref() {
                    Some("link") => self.act(i, Action::Open),
                    Some("text") => self.act(i, Action::Copy),
                    Some(_) => {
                        if let Some(card) = self.state.borrow_mut().cards.get_mut(i) {
                            card.is_picked = !card.is_picked;
                        }
                        self.area.queue_draw();
                    }
                    None => {}
                }
            }
        }
    }

    fn open_menu(self: &Rc<Self>) {
        let menu = app().menu();
        menu.set_attach_widget(Some(&self.area));
        menu.popup_at_pointer(None);
        self.state.borrow_mut().quiet = 0.0;
    }

    // What prints do

    fn act(self: &Rc<Self>, i: usize, action: Action) {
        let Some((item, path)) = self.state.borrow().cards.get(i).map(|card| (card.item.clone(), card.path.clone())) else { return };
        match action {
            Action::Copy => {
                self.copy(&item, &path);
                if let Some(card) = self.state.borrow_mut().cards.get_mut(i) {
                    card.copied_until = Some(Instant::now() + Duration::from_secs(1));
                }
                let area = self.area.clone();
                glib::timeout_add_local_once(Duration::from_millis(1050), move || area.queue_draw());
                if item.meta.has_file() {
                    self.say(Some("Copied."));
                }
            }
            Action::Remove => self.shelf.lock().unwrap().remove(&[item.id.clone()]),
            Action::Save => self.save(&path),
            Action::Open => {
                // Only web links, and only through the browser.
                if let Some(link) = link_in(&item.meta)
                    && (link.starts_with("https://") || link.starts_with("http://"))
                {
                    let _ = gio::AppInfo::launch_default_for_uri(&link, None::<&gio::AppLaunchContext>);
                }
            }
        }
        if action == Action::Remove {
            self.forget_missing();
        }
        self.used();
        self.area.queue_draw();
    }

    fn copy(&self, item: &Item, path: &std::path::Path) {
        let clipboard = clipboard();
        self.state.borrow_mut().is_own_copy_coming = true;
        if !item.meta.has_file() {
            clipboard.set_text(item.meta.text.as_deref().unwrap_or(""));
            return;
        }
        let uri = glib::filename_to_uri(path, None).map(|uri| uri.to_string()).unwrap_or_default();
        let picture = if item.meta.kind == "image" { std::fs::read(path).ok().filter(|_| item.meta.mime == "image/png") } else { None };
        let mut targets = vec![
            gtk::TargetEntry::new("x-special/gnome-copied-files", gtk::TargetFlags::empty(), 0),
            gtk::TargetEntry::new("text/uri-list", gtk::TargetFlags::empty(), 1),
        ];
        if picture.is_some() {
            targets.push(gtk::TargetEntry::new("image/png", gtk::TargetFlags::empty(), 2));
        }
        let _ = clipboard.set_with_data(&targets, move |_, data, info| match info {
            0 => data.set(&gdk::Atom::intern("x-special/gnome-copied-files"), 8, format!("copy\n{uri}").as_bytes()),
            1 => {
                data.set_uris(&[uri.as_str()]);
            }
            _ => {
                if let Some(png) = &picture {
                    data.set(&gdk::Atom::intern("image/png"), 8, png);
                }
            }
        });
    }

    /// Copies it to Downloads, where nothing cleans it up.
    fn save(self: &Rc<Self>, source: &std::path::Path) {
        let downloads = glib::user_special_dir(glib::UserDirectory::Downloads)
            .unwrap_or_else(|| glib::home_dir().join("Downloads"));
        let name = source.file_stem().map(|s| s.to_string_lossy().to_string()).unwrap_or_default();
        let ending = source.extension().map(|e| format!(".{}", e.to_string_lossy())).unwrap_or_default();
        let mut target = downloads.join(source.file_name().unwrap_or_default());
        let mut copy = 2;
        while target.exists() {
            target = downloads.join(format!("{name} {copy}{ending}"));
            copy += 1;
        }
        let saved = std::fs::create_dir_all(&downloads).and_then(|_| std::fs::copy(source, &target));
        match saved {
            Ok(_) => {
                self.say(Some("Saved to Downloads."));
                let road = Rc::downgrade(self);
                glib::timeout_add_local_once(Duration::from_millis(2500), move || {
                    if let Some(road) = road.upgrade()
                        && road.state.borrow().bubble.as_deref() == Some("Saved to Downloads.")
                    {
                        road.say(None);
                    }
                });
            }
            Err(error) => self.say(Some(&format!("Couldn't save it: {error}"))),
        }
    }

    // Arrivals

    /// The car sets off while the bytes are still in the air.
    pub fn expect(self: &Rc<Self>) {
        let road = self.clone();
        spawn(async move { road.work().await });
    }

    pub fn print(self: &Rc<Self>, id: String) {
        {
            let mut state = self.state.borrow_mut();
            if state.queue.contains(&id) || state.cards.iter().any(|card| card.item.id == id) {
                return;
            }
            state.queue.push_back(id);
        }
        self.expect();
    }

    async fn work(self: Rc<Self>) {
        self.stop_patience();
        {
            let mut state = self.state.borrow_mut();
            if state.is_printing {
                return;
            }
            state.is_printing = true;
            // It can print while it waits. Otherwise let it finish its errand first.
            if state.mode == Mode::Catching && state.is_waiting {
                state.mode = Mode::Arrivals;
            }
        }
        while self.state.borrow().mode == Mode::Catching {
            wait(0.1).await;
        }
        if self.state.borrow().mode == Mode::Hidden {
            self.drive_in(Mode::Arrivals, 0.5).await;
        }
        loop {
            let next = self.state.borrow_mut().queue.pop_front();
            let Some(id) = next else { break };
            let found = {
                let shelf = self.shelf.lock().unwrap();
                shelf.find(&id).filter(|item| item.is_ready).map(|item| (item.clone(), shelf.path_of(item)))
            };
            let Some((item, path)) = found else { continue };
            let pace = (2.2 / (self.state.borrow().queue.len() as f64 + 1.0)).clamp(0.16, 0.5);
            let scale = self.state.borrow().scale;
            let mut card = Card::new(item, path, scale);
            card.frame = Tween::go(0.0, card.width + GAP, pace, Ease::Linear);
            self.state.borrow_mut().cards.insert(0, card);
            self.animate();
            wait(pace).await;
        }
        {
            let mut state = self.state.borrow_mut();
            state.is_printing = false;
            state.was_used = false;
        }
        self.leave_later();
    }

    pub fn forget_missing(self: &Rc<Self>) {
        let leave = {
            let shelf = self.shelf.lock().unwrap();
            let mut state = self.state.borrow_mut();
            state.cards.retain(|card| shelf.find(&card.item.id).is_some());
            state.mode == Mode::Arrivals && state.cards.is_empty() && !state.is_printing && !state.is_waiting
        };
        self.area.queue_draw();
        if leave {
            self.away();
        }
    }

    // Coming and going

    /// Ctrl+Alt+7: everything from the last 24 hours, or away with it.
    pub fn toggle(self: &Rc<Self>) {
        let ready = self.shelf.lock().unwrap().items.iter().filter(|item| item.is_ready).count();
        let is_showing = {
            let state = self.state.borrow();
            state.mode == Mode::Everything || (state.mode == Mode::Arrivals && state.cards.len() >= ready)
        };
        if is_showing { self.away() } else { self.show_everything() }
    }

    pub fn show_everything(self: &Rc<Self>) {
        let road = self.clone();
        spawn(async move {
            let was_hidden = {
                let mut state = road.state.borrow_mut();
                if state.mode == Mode::Everything {
                    return;
                }
                let was_hidden = state.mode == Mode::Hidden;
                state.mode = Mode::Everything;
                was_hidden
            };
            road.set_waiting(false);
            road.say(None);
            let all: Vec<(Item, PathBuf)> = {
                let shelf = road.shelf.lock().unwrap();
                shelf.items.iter().filter(|item| item.is_ready).map(|item| (item.clone(), shelf.path_of(item))).collect()
            };
            {
                let mut state = road.state.borrow_mut();
                let scale = state.scale;
                for (item, path) in all {
                    if state.queue.contains(&item.id) || state.cards.iter().any(|card| card.item.id == item.id) {
                        continue;
                    }
                    let mut card = Card::new(item, path, scale);
                    card.frame = Tween::still(card.width + GAP);
                    state.cards.push(card);
                }
                // Newest next to the car.
                state.cards.sort_by(|a, b| b.item.arrived_at.cmp(&a.item.arrived_at));
                state.was_used = false;
                state.scroll = 0.0;
            }
            if road.state.borrow().cards.is_empty() {
                road.say(Some(if app().is_paired() { "Nothing here yet." } else { "Pair your phone first." }));
            }
            if was_hidden {
                road.arrange();
                let start = road.convoy_width();
                road.roll(start, 0.0, 0.35, Ease::Out).await;
            } else {
                road.area.queue_draw();
            }
            road.leave_later();
        });
    }

    pub fn away(self: &Rc<Self>) {
        let road = self.clone();
        spawn(async move {
            if road.state.borrow().mode != Mode::Hidden {
                road.drive_off(0.25).await;
            }
        });
    }

    /// Sets off at once, and is there when the returned future is done.
    fn drive_in(self: &Rc<Self>, next: Mode, seconds: f64) -> impl Future<Output = ()> + 'static {
        {
            let mut state = self.state.borrow_mut();
            state.mode = next;
            state.cards.clear();
            state.scroll = 0.0;
        }
        self.arrange();
        self.roll(CAR_W + EDGE, 0.0, seconds, Ease::Out)
    }

    async fn drive_off(self: &Rc<Self>, seconds: f64) {
        if self.state.borrow().mode == Mode::Hidden {
            return;
        }
        self.stop_patience();
        self.state.borrow_mut().mode = Mode::Hidden;
        self.set_waiting(false);
        let end = self.convoy_width();
        self.roll(0.0, end, seconds, Ease::In).await;
        // Something may have called it back while it was leaving.
        if self.state.borrow().mode != Mode::Hidden {
            return;
        }
        self.finish();
    }

    /// Away to the left, where the phone must be.
    async fn speed_away(self: &Rc<Self>) {
        self.set_waiting(false);
        self.say(None);
        {
            let mut state = self.state.borrow_mut();
            state.is_road_hidden = true;
            state.has_dust = true;
        }
        let width = self.state.borrow().width;
        self.roll(0.0, -width, 0.65, Ease::InCubic).await;
        self.finish();
        self.state.borrow_mut().mode = Mode::Hidden;
    }

    fn finish(&self) {
        self.window.hide();
        let mut state = self.state.borrow_mut();
        state.bubble = None;
        state.cards.clear();
        state.is_road_hidden = false;
        state.has_dust = false;
        state.hover = None;
        state.pressed = None;
    }

    fn convoy_width(&self) -> f64 {
        let state = self.state.borrow();
        let now = Instant::now();
        let total: f64 = state.cards.iter().map(|card| card.frame.value(now)).sum();
        CAR_W + total.min((state.width - CAR_W - 20.0 - EDGE).max(0.0)) + EDGE + 20.0
    }

    /// Top right of the screen with the mouse on it.
    fn arrange(&self) {
        let Some(display) = gdk::Display::default() else { return };
        let monitor = display
            .default_seat()
            .and_then(|seat| seat.pointer())
            .and_then(|pointer| {
                let (_, x, y) = pointer.position();
                display.monitor_at_point(x, y)
            })
            .or_else(|| display.primary_monitor())
            .or_else(|| display.monitor(0));
        let area = monitor.map(|monitor| monitor.workarea()).unwrap_or_else(|| gdk::Rectangle::new(0, 0, 1280, 800));
        let width = (CAR_W + 260.0).max(area.width() as f64 * 0.72).round();
        self.is_composited.set(WidgetExt::screen(&self.window).is_some_and(|screen| screen.is_composited()));
        {
            let mut state = self.state.borrow_mut();
            state.width = width;
            state.slide = Tween::still(width);
            state.shape.clear();
        }
        self.area.set_size_request(width as i32, HEIGHT as i32);
        self.window.resize(width as i32, HEIGHT as i32);
        self.window.move_(area.x() + area.width() - width as i32, area.y());
        self.window.show_all();
        if !self.is_x11 {
            self.window.set_keep_above(true);
        }
    }

    /// Moves the car and everything behind it. It starts at once; the future is done when it has arrived.
    fn roll(self: &Rc<Self>, start: f64, end: f64, seconds: f64, ease: Ease) -> impl Future<Output = ()> + 'static {
        let roll = {
            let mut state = self.state.borrow_mut();
            state.rolls += 1;
            state.slide = Tween::go(start, end, seconds, ease);
            state.rolls
        };
        self.animate();
        let road = self.clone();
        async move {
            wait(seconds).await;
            if road.state.borrow().rolls == roll {
                road.state.borrow_mut().slide = Tween::still(end);
                road.area.queue_draw();
            }
        }
    }

    // Leaving by itself

    fn used(self: &Rc<Self>) {
        self.state.borrow_mut().was_used = true;
        self.leave_later();
    }

    fn stop_patience(&self) {
        if let Some(source) = self.state.borrow_mut().patience.take() {
            source.remove();
        }
    }

    fn leave_later(self: &Rc<Self>) {
        self.stop_patience();
        let should = {
            let mut state = self.state.borrow_mut();
            state.quiet = 0.0;
            (matches!(state.mode, Mode::Arrivals | Mode::Everything) || state.is_waiting) && !state.is_printing
        };
        if !should {
            return;
        }
        let road = Rc::downgrade(self);
        let source = glib::timeout_add_local(Duration::from_millis(500), move || {
            let Some(road) = road.upgrade() else { return glib::ControlFlow::Break };
            if road.count_quiet() { glib::ControlFlow::Continue } else { glib::ControlFlow::Break }
        });
        self.state.borrow_mut().patience = Some(source);
    }

    /// Goes soon once it has been of use, and gives you time if it hasn't. Counts from the last moment the
    /// mouse was on it, so it never leaves from under your hand. False once it's time to go.
    fn count_quiet(self: &Rc<Self>) -> bool {
        let (go, speed) = {
            let mut state = self.state.borrow_mut();
            state.quiet = if state.is_dragging || state.is_sending || state.is_mouse_over { 0.0 } else { state.quiet + 0.5 };
            let patience = if state.was_used || (state.cards.is_empty() && !state.is_waiting) { 20.0 } else { 120.0 };
            (state.quiet >= patience, state.mode == Mode::Catching && state.carried > 0)
        };
        if !go {
            return true;
        }
        self.state.borrow_mut().patience = None;
        let road = self.clone();
        spawn(async move {
            if speed && app().phone().is_some() { road.speed_away().await } else { road.drive_off(0.5).await }
        });
        false
    }

    // To the phone

    /// Copied within the last minute and not sent yet. What was copied earlier has probably been forgotten
    /// about, and what a password manager copied is never sent without asking twice.
    fn has_fresh_copy(&self) -> bool {
        {
            let state = self.state.borrow();
            let is_recent = state.copied_at.is_some_and(|at| at.elapsed() < Duration::from_secs(60));
            if !is_recent || state.copies == state.last_copy_sent || state.copies == state.own_copy {
                return false;
            }
        }
        let targets = clipboard().wait_for_targets().unwrap_or_default();
        !parcel::is_secret(&targets) && parcel::has_something(&targets)
    }

    /// Ctrl+Alt+8: calls the car. Something just copied goes right away. Otherwise the car waits for things to
    /// be dropped on it, and calling again sends whatever was copied.
    pub fn call(self: &Rc<Self>) {
        if !app().is_paired() {
            app().show_pairing();
            return;
        }
        let is_first_call = !self.state.borrow().is_waiting;
        if is_first_call {
            {
                let mut state = self.state.borrow_mut();
                state.carried = 0;
                state.was_used = false;
            }
            self.set_waiting(true);
            self.say(None);
            if self.state.borrow().mode == Mode::Hidden {
                spawn(self.drive_in(Mode::Catching, 0.28));
            }
        }
        if !is_first_call || self.has_fresh_copy() {
            self.send_copied();
        } else {
            self.say(Some("Copy something, or drop it on me"));
            self.leave_later();
        }
    }

    /// Sends what was copied, once, however often it's asked to.
    fn send_copied(self: &Rc<Self>) {
        let copy = self.state.borrow().copies;
        if copy == self.state.borrow().last_copy_sent {
            self.say(Some("I've sent that one. Copy something new."));
            self.leave_later();
            return;
        }
        self.state.borrow_mut().last_copy_sent = copy;
        let things = parcel::from_clipboard(&clipboard());
        let road = self.clone();
        spawn(async move { road.send(things, true).await });
    }

    async fn send(self: Rc<Self>, things: Result<Vec<Thing>, parcel::Refusal>, is_copy: bool) {
        if !app().is_paired() {
            app().show_pairing();
            return;
        }
        while self.state.borrow().is_sending {
            wait(0.05).await;
        }
        self.state.borrow_mut().is_sending = true;
        let mut sent = 0;
        let mut refusals = Vec::new();
        match things {
            Err(refusal) => refusals.push(refusal),
            Ok(things) => {
                for thing in things {
                    let outbox = app().outbox();
                    let done = gio::spawn_blocking(move || {
                        let (meta, file) = parcel::load(thing)?;
                        outbox.send(meta, file).map_err(|_| "I couldn't keep that for the phone.".to_string())
                    })
                    .await;
                    match done {
                        Ok(Ok(())) => sent += 1,
                        Ok(Err(refusal)) => refusals.push(refusal),
                        Err(_) => refusals.push("I couldn't read that.".into()),
                    }
                }
            }
        }
        {
            let mut state = self.state.borrow_mut();
            state.is_sending = false;
            // Nothing went, so it may be tried again.
            if is_copy && sent == 0 {
                state.last_copy_sent = 0;
            }
            state.carried += sent;
        }
        let is_on_its_way = sent > 0 && app().phone().is_some();
        if self.state.borrow().mode == Mode::Hidden {
            self.drive_in(Mode::Catching, 0.28).await;
        }
        let (carried, is_waiting) = {
            let state = self.state.borrow();
            (state.carried, state.is_waiting)
        };
        let words = if sent == 0 {
            refusals.first().cloned().unwrap_or_else(parcel::copy_first)
        } else if !is_on_its_way {
            "Saved. Open Shoooot on your phone to get it.".into()
        } else if !refusals.is_empty() {
            format!("Took {sent}. Left {}.", refusals.len())
        } else if is_waiting {
            if carried == 1 { "Got it! Any more?".into() } else { format!("That's {carried} sent! Any more?") }
        } else {
            format!("Off to {}!", app().phone_name())
        };
        self.say(Some(&words));
        if sent > 0 {
            self.state.borrow_mut().was_used = true;
        }
        if self.state.borrow().mode != Mode::Catching || is_waiting {
            self.leave_later();
            return;
        }
        wait(if is_on_its_way { 0.8 } else { 3.0 }).await;
        if is_on_its_way { self.speed_away().await } else { self.drive_off(0.4).await }
    }

    pub fn say_not_kept(self: &Rc<Self>, meta: Meta) {
        let road = self.clone();
        spawn(async move {
            if road.state.borrow().mode == Mode::Hidden {
                road.drive_in(Mode::Catching, 0.28).await;
            }
            let name = if meta.name.is_empty() { "that".to_string() } else { meta.name.clone() };
            road.say(Some(&format!("Your phone couldn't save {name}.")));
            wait(3.5).await;
            let (mode, is_waiting) = {
                let state = road.state.borrow();
                (state.mode, state.is_waiting)
            };
            if mode == Mode::Catching && !is_waiting {
                road.drive_off(0.4).await;
            }
        });
    }

    fn set_waiting(&self, is_on: bool) {
        self.state.borrow_mut().is_waiting = is_on;
        self.area.queue_draw();
    }

    fn say(&self, words: Option<&str>) {
        self.state.borrow_mut().bubble = words.map(str::to_string);
        self.area.queue_draw();
    }
}

fn pill_size(cr: &cairo::Context, words: &str, has_symbol: bool) -> f64 {
    let (w, _) = Words::new(words, 11.5).bold().measure(cr);
    w + if has_symbol { 9.0 + 12.0 + 5.0 + 10.0 } else { 20.0 }
}

fn draw_pill(cr: &cairo::Context, at: Rect, words: &str, symbol: Option<Symbol>, back: draw::Color, fore: draw::Color, is_hovered: bool) {
    let alpha = if is_hovered { 0.84 } else { 1.0 };
    paint(cr, draw::with_alpha(back, alpha));
    rounded(cr, at, at.h / 2.0);
    let _ = cr.fill();
    let mut x = at.x + if symbol.is_some() { 9.0 } else { 10.0 };
    if let Some(symbol) = symbol {
        draw::symbol(cr, symbol, x, at.y + at.h / 2.0 - 6.0, fore);
        x += 17.0;
    }
    let text = Words::new(words, 11.5).bold();
    let (_, h) = text.measure(cr);
    text.draw(cr, x, at.y + (at.h - h) / 2.0, fore);
}

fn round_button(cr: &cairo::Context, at: Rect, symbol: Symbol, is_hovered: bool) {
    paint(cr, (0.11, 0.11, 0.12, if is_hovered { 0.72 } else { 0.85 }));
    rounded(cr, at, at.w / 2.0);
    let _ = cr.fill();
    draw::symbol(cr, symbol, at.x + (at.w - 12.0) / 2.0, at.y + (at.h - 12.0) / 2.0, draw::WHITE);
}

#[allow(clippy::too_many_arguments)]
fn draw_card(cr: &cairo::Context, card: &Card, at: Rect, is_hovered: bool, hover: Option<Hit>, i: usize, hits: &mut Vec<(Rect, Hit)>, now: Instant) {
    let meta = &card.item.meta;
    shadow(cr, at, 2.0, 1.0);
    paint(cr, draw::PAPER);
    if meta.has_file() {
        cr.rectangle(at.x, at.y, at.w, at.h);
    } else {
        draw::torn(cr, at);
    }
    let _ = cr.fill();

    if let Some(picture) = &card.picture {
        draw::cover(cr, picture, Rect::new(at.x + 3.0, at.y + 3.0, at.w - 6.0, at.h - 6.0));
    } else if meta.has_file() {
        let size = meta.size;
        let weight = if size < 1000 { format!("{size} bytes") } else if size < 1_000_000 { format!("{} KB", size / 1000) } else { format!("{:.1} MB", size as f64 / 1e6) };
        let name = Words::new(&meta.name, 11.0).bold().wrap(at.w - 16.0, 2).center();
        let (_, name_h) = name.measure(cr);
        let block = 36.0 + 7.0 + name_h + 14.0;
        let mut y = at.y + (at.h - block) / 2.0;
        if let Some(icon) = &card.icon {
            let _ = cr.save();
            let icon_scale = 36.0 / icon.width() as f64;
            cr.translate(at.x + (at.w - 36.0) / 2.0, y);
            cr.scale(icon_scale, icon_scale);
            cr.set_source_pixbuf(icon, 0.0, 0.0);
            let _ = cr.paint();
            let _ = cr.restore();
        }
        y += 43.0;
        name.draw(cr, at.x + 8.0, y, draw::INK);
        Words::new(&weight, 10.0).wrap(at.w - 16.0, 1).center().draw(cr, at.x + 8.0, y + name_h, draw::FAINT);
    } else if meta.kind == "link" {
        let link = meta.text.as_deref().unwrap_or("");
        let after = link.split_once("://").map(|(_, rest)| rest).unwrap_or(link);
        let (host, path) = after.split_once('/').map(|(host, path)| (host, format!("/{path}"))).unwrap_or((after, String::new()));
        let host = host.strip_prefix("www.").unwrap_or(host);
        let (_, host_h) = Words::new(host, 13.5).bold().wrap(at.w - 22.0, 1).draw(cr, at.x + 11.0, at.y + 10.0, draw::INK);
        let rest = if path.is_empty() || path == "/" { link.to_string() } else { path };
        Words::new(&rest, 11.0).mono().wrap(at.w - 22.0, 2).draw(cr, at.x + 11.0, at.y + 12.0 + host_h, draw::FAINT);
    } else {
        let text = meta.text.as_deref().unwrap_or("").trim();
        let lines = if is_hovered { 4 } else { 6 };
        Words::new(text, 11.5).mono().wrap(at.w - 22.0, lines).draw(cr, at.x + 11.0, at.y + 10.0, draw::INK);
    }

    if meta.has_file() {
        paint(cr, if card.is_picked { draw::SIGNAL } else { (0.0, 0.0, 0.0, 0.09) });
        let thickness = if card.is_picked { 3.0 } else { 1.0 };
        cr.set_line_width(thickness);
        cr.rectangle(at.x + thickness / 2.0, at.y + thickness / 2.0, at.w - thickness, at.h - thickness);
        let _ = cr.stroke();
        // A circle to pick it with.
        let tick = Rect::new(at.x + 7.0, at.bottom() - 26.0, 19.0, 19.0);
        paint(cr, if card.is_picked { draw::SIGNAL } else { (0.0, 0.0, 0.0, 0.28) });
        rounded(cr, tick, 9.5);
        let _ = cr.fill_preserve();
        paint(cr, draw::WHITE);
        cr.set_line_width(1.5);
        let _ = cr.stroke();
        if card.is_picked {
            draw::symbol(cr, Symbol::Tick, tick.x + 3.5, tick.y + 3.5, draw::WHITE);
        }
        if is_hovered {
            let copy = Rect::new(at.right() - 4.0 - 46.0, at.y + 5.0, 22.0, 22.0);
            let remove = Rect::new(at.right() - 4.0 - 23.0, at.y + 5.0, 22.0, 22.0);
            let save = Rect::new(at.right() - 5.0 - 22.0, at.bottom() - 5.0 - 22.0, 22.0, 22.0);
            for (rect, symbol, action) in [(copy, Symbol::Copy, Action::Copy), (remove, Symbol::Remove, Action::Remove), (save, Symbol::Save, Action::Save)] {
                round_button(cr, rect, symbol, hover == Some(Hit::Button(i, action)));
                hits.push((rect, Hit::Button(i, action)));
            }
        }
    } else if is_hovered || meta.kind == "link" {
        // A link always shows what it can do. Words wait for the mouse.
        let copied = card.copied_until.is_some_and(|until| until > now);
        let mut pills: Vec<(&str, Symbol, Action, draw::Color)> = Vec::new();
        if link_in(meta).is_some() {
            pills.push((if meta.kind == "link" { "Open" } else { "Open link" }, Symbol::Open, Action::Open, draw::INK));
        }
        pills.push((if copied { "Copied" } else { "Copy" }, Symbol::Copy, Action::Copy, if copied { draw::SIGNAL } else { draw::INK }));
        let widths: Vec<f64> = pills.iter().map(|(words, ..)| pill_size(cr, words, true)).collect();
        let total = widths.iter().sum::<f64>() + 6.0 * (widths.len() as f64 - 1.0);
        let mut x = at.x + (at.w - total) / 2.0;
        for ((words, symbol, action, back), w) in pills.into_iter().zip(widths) {
            let rect = Rect::new(x, at.bottom() - 14.0 - 26.0, w, 26.0);
            draw_pill(cr, rect, words, Some(symbol), back, draw::WHITE, hover == Some(Hit::Button(i, action)));
            hits.push((rect, Hit::Button(i, action)));
            x += w + 6.0;
        }
    }
}
