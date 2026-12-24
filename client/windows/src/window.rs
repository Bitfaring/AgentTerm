//! The window: what Windows tells it, turned into what the [`Desk`] and the core are asked to do.

mod act;
mod keyboard;
mod mouse;
mod native;
mod paint;
mod transfer;

use std::{
    cell::RefCell,
    collections::HashMap,
    path::PathBuf,
    sync::{
        Arc,
        atomic::{AtomicBool, AtomicIsize, Ordering},
        mpsc::Receiver,
    },
    time::{Duration, Instant},
};

use agentterm_client::local;
use agentterm_desktop::{Beginning, Desk, settings::Settings};
use agentterm_model::{Action as Press, App, Change, Screen, Side};
use agentterm_protocol::{DeviceKind, SessionId};
use windows::{
    Win32::{
        Foundation::{HWND, LPARAM, LRESULT, POINT, RECT, WPARAM},
        Graphics::{Dwm::*, Gdi::*},
        System::LibraryLoader::GetModuleHandleW,
        UI::{
            Controls::WM_MOUSELEAVE,
            HiDpi::*,
            Input::{Ime::*, KeyboardAndMouse::*},
            Shell::*,
            WindowsAndMessaging::*,
        },
    },
    core::{HSTRING, PCWSTR, Result, w},
};

use self::mouse::{Drag, button_of, is_window_button};
use crate::{
    chrome::{Action, HalfPlace, Hit, Item, Layout, Pointer, Popup},
    draw::{Card, Pace, Renderer},
    fields, folders,
    grid::Grid,
    host::{self, CHANNEL},
    views::Field,
    words,
};

/// The model has changed, on whatever thread it did.
const CHANGED: u32 = WM_APP + 1;
/// The icon in the program's resources.
const ICON: usize = 1;

/// The fields in views are windows of their own, which this one does not draw over.
const USUAL_STYLE: WINDOW_STYLE = WINDOW_STYLE(WS_OVERLAPPEDWINDOW.0 | WS_CLIPCHILDREN.0);

const BLINK: usize = 1;
const COUNTDOWN: usize = 2;
const SCROLL: usize = 3;
/// A cursor nobody types at stops blinking, and the window then does nothing at all.
const BLINKS_FOR: Duration = Duration::from_secs(10);

/// Before the computer and the folder that the window is for, when the program is started.
const BEGINNING: &str = "--in";
const CLASS: PCWSTR = w!("AgentTermWindow");
const SMALLEST: (f32, f32) = (480.0, 320.0);

thread_local! {
    static WINDOW: RefCell<Option<Window>> = const { RefCell::new(None) };
}

/// What has to wait until the window is not borrowed: Windows answers these by calling it again.
enum After {
    Show(SHOW_WINDOW_CMD),
    Close,
    Place(RECT),
    Title(String),
    FullScreen(bool),
    Fields(Vec<Field>, f32),
    /// The keys go to the window itself again.
    Focus,
    ChoosePluginFile,
    /// Where the dialog opens.
    ChooseFolder(Option<String>),
}

/// Said by the model's threads, read by the window's.
#[derive(Default)]
struct Signal {
    window: AtomicIsize,
    has_state: AtomicBool,
    has_screen: AtomicBool,
    is_posted: AtomicBool,
}

impl Signal {
    fn say(&self, change: Change) {
        match change {
            Change::State => self.has_state.store(true, Ordering::Release),
            Change::Screen => self.has_screen.store(true, Ordering::Release),
        }
        // One message waits however much comes in: a flood of output is drawn at the screen's pace.
        if !self.is_posted.swap(true, Ordering::AcqRel) {
            let window = HWND(self.window.load(Ordering::Acquire) as *mut _);
            // SAFETY: a plain call; it fails when the window is gone, and then nothing is drawn.
            _ = unsafe { PostMessageW(Some(window), CHANGED, WPARAM(0), LPARAM(0)) };
        }
    }
}

/// A terminal as it was read last.
struct Shown {
    screen: Screen,
    /// The session it was read from.
    of: Option<SessionId>,
}

impl Shown {
    fn new() -> Result<Self> {
        let screen = Screen::new().map_err(|error| failed(&error.to_string()))?;
        Ok(Self { screen, of: None })
    }
}

struct Window {
    handle: HWND,
    app: App,
    desk: Desk,
    signal: Arc<Signal>,
    renderer: Option<Renderer>,
    /// What draws, once there was much to draw.
    card: Option<Card>,
    /// The card, while it is made ready, or how that failed.
    loading: Option<Receiver<Result<Card>>>,
    pace: Pace,
    grid: Option<Grid>,
    /// What each half shows.
    screens: [Shown; 2],
    layout: Layout,
    halves: Vec<HalfPlace>,
    size: (f32, f32),
    scale: f32,
    hits: Vec<Hit>,
    popup: Option<Popup>,
    /// What a click opens, while Control is held.
    link: Option<String>,
    /// A menu over the dialog, where it is and how far it is scrolled, and can be.
    choices: Option<((f32, f32), Vec<Item>)>,
    chosen_from: (f32, f32),
    pointer: Option<(f32, f32)>,
    pressed: Option<Action>,
    drag: Option<Drag>,
    /// How far the list at the left and the dialog's list are scrolled, and can be.
    scrolled: (f32, f32),
    can_scroll: (f32, f32),
    /// The view the list at the left was last scrolled in, or none for the sessions.
    listed: Option<String>,
    wheel: f32,
    /// Whether the keys go to the terminal.
    has_focus: bool,
    is_lit: bool,
    typed_at: Instant,
    composing: String,
    /// The first half of a character that comes in two messages.
    half: Option<u16>,
    is_copied: bool,
    title: String,
    /// How many times the dialog that adds a computer was opened.
    adds: u32,
    started: Instant,
    /// How far each view is scrolled, and can be.
    turned: HashMap<String, (f32, f32)>,
    /// As high as what is in the area at the top.
    top_height: f32,
    fields: Vec<Field>,
    after: Vec<After>,
}

pub fn run() -> Result<()> {
    // SAFETY: the window's own thread, for as long as it runs.
    unsafe {
        // The manifest says it too; without one, as in a test, this does.
        _ = SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
        let module = GetModuleHandleW(None)?;
        RegisterClassExW(&WNDCLASSEXW {
            cbSize: size_of::<WNDCLASSEXW>() as u32,
            lpfnWndProc: Some(procedure),
            hInstance: module.into(),
            hIcon: LoadIconW(Some(module.into()), PCWSTR(ICON as *const u16)).unwrap_or_default(),
            lpszClassName: CLASS,
            ..Default::default()
        });
        let folder = local::folder(CHANNEL).map_err(|error| failed(&error.to_string()))?;
        let settings = Settings::load(folder.join("window.json"));
        let handle = CreateWindowExW(
            WINDOW_EX_STYLE(0),
            CLASS,
            &HSTRING::from(words::APP),
            USUAL_STYLE,
            CW_USEDEFAULT,
            CW_USEDEFAULT,
            CW_USEDEFAULT,
            CW_USEDEFAULT,
            None,
            None,
            Some(module.into()),
            None,
        )?;
        let is_dark = windows::core::BOOL::from(true);
        _ = DwmSetWindowAttribute(
            handle,
            DWMWA_USE_IMMERSIVE_DARK_MODE,
            (&raw const is_dark).cast(),
            size_of_val(&is_dark) as u32,
        );
        DragAcceptFiles(handle, true);

        let show = native::place(handle, &settings);
        let window = Window::new(handle, folder.join("app"), settings, beginning())?;
        WINDOW.with(|slot| *slot.borrow_mut() = Some(window));
        _ = ShowWindow(handle, show);

        let mut message = MSG::default();
        while GetMessageW(&mut message, None, 0, 0).as_bool() {
            let is_key = matches!(message.message, WM_KEYDOWN | WM_SYSKEYDOWN);
            if is_key && message.hwnd == handle && key_down(&message) {
                continue;
            }
            if is_key && let Some(used) = fields::key(&message) {
                if let fields::Key::Act(action) = used {
                    with_window(|window| window.act(action));
                }
                continue;
            }
            _ = TranslateMessage(&message);
            DispatchMessageW(&message);
        }
    }
    Ok(())
}

fn beginning() -> Option<Beginning> {
    let mut given = std::env::args()
        .skip_while(|argument| argument != BEGINNING)
        .skip(1);
    Some(Beginning {
        computer: given.next()?,
        folder: given.next()?,
    })
}

pub fn failed(text: &str) -> windows::core::Error {
    windows::core::Error::new(windows::Win32::Foundation::E_FAIL, text)
}

/// True when the key was used, and must not become a character too.
fn key_down(message: &MSG) -> bool {
    let answer = with_window(|window| window.key(VIRTUAL_KEY(message.wParam.0 as u16)));
    answer.unwrap_or(false)
}

/// Runs what waits after it. `None` while the window is not there, or is borrowed already.
fn with_window<T>(act: impl FnOnce(&mut Window) -> T) -> Option<T> {
    let (answer, handle, after) = WINDOW.with(|slot| {
        let mut slot = slot.try_borrow_mut().ok()?;
        let window = slot.as_mut()?;
        let answer = act(window);
        Some((answer, window.handle, std::mem::take(&mut window.after)))
    })?;
    for step in after {
        // SAFETY: plain calls about a window that is there.
        unsafe {
            match step {
                After::Show(how) => _ = ShowWindow(handle, how),
                After::Close => _ = PostMessageW(Some(handle), WM_CLOSE, WPARAM(0), LPARAM(0)),
                After::Place(rect) => native::move_to(handle, rect, SWP_FRAMECHANGED),
                After::Title(title) => _ = SetWindowTextW(handle, &HSTRING::from(title)),
                After::FullScreen(is_full) => native::full_screen(handle, is_full),
                After::Fields(wanted, size) => {
                    fields::arrange(handle, wanted, size);
                    // What is drawn may depend on what is written in them.
                    _ = InvalidateRect(Some(handle), None, false);
                }
                After::Focus => _ = SetFocus(Some(handle)),
                After::ChooseFolder(first) => choose_folder(handle, first.as_deref()),
                After::ChoosePluginFile => {
                    if let Some(file) = native::choose_plugin_file(handle) {
                        look_at_plugin_file(&file);
                    }
                }
            }
        }
    }
    Some(answer)
}

fn look_at_plugin_file(file: &str) {
    WINDOW.with_borrow(|window| {
        if let Some(window) = window {
            window.app.look_at_plugin(Some(file), None);
        }
    });
}

fn choose_folder(handle: HWND, first: Option<&str>) {
    let chosen = folders::choose(handle, first);
    with_window(|window| match chosen {
        Ok(Some(folder)) => window.act(Action::OpenFolder(folder)),
        Ok(None) => window.desk.choose_none(),
        Err(error) => window.app.say(&error.message()),
    });
}

extern "system" fn procedure(handle: HWND, message: u32, w: WPARAM, l: LPARAM) -> LRESULT {
    // SAFETY: Windows' own values, passed on or read as the message says they are.
    unsafe {
        match message {
            // Before there is a window, and while one is borrowed.
            WM_NCCALCSIZE if w.0 != 0 => return native::frame(handle, w, l),
            WM_ERASEBKGND => return LRESULT(1),
            WM_CTLCOLOREDIT => return fields::paint(w),
            WM_DESTROY => {
                WINDOW.with(|slot| {
                    if let Ok(mut slot) = slot.try_borrow_mut() {
                        *slot = None;
                    }
                });
                PostQuitMessage(0);
                return LRESULT(0);
            }
            _ => {}
        }
        match with_window(|window| window.message(message, w, l)).flatten() {
            Some(answer) => answer,
            None => DefWindowProcW(handle, message, w, l),
        }
    }
}

fn point(l: LPARAM) -> (i32, i32) {
    (i32::from(l.0 as i16), i32::from((l.0 >> 16) as i16))
}

impl Window {
    fn new(handle: HWND, folder: PathBuf, settings: Settings, beginning: Option<Beginning>) -> Result<Self> {
        let signal = Arc::new(Signal::default());
        signal.window.store(handle.0 as isize, Ordering::Release);
        let said = signal.clone();
        let app = App::on_a_host(
            folder,
            local::computer_name(),
            DeviceKind::Windows,
            Some(Box::new(host::reach)),
            move |change| said.say(change),
        );
        app.set_cursor(settings.cursor.style());
        let computer = beginning
            .as_ref()
            .map_or(App::HERE, |begin| begin.computer.as_str());
        app.connect(computer);
        let mut desk = Desk::new(settings);
        if let Some(beginning) = beginning {
            desk.begin_in(beginning);
        }
        let mut window = Self {
            handle,
            desk,
            app,
            signal,
            renderer: None,
            card: None,
            loading: None,
            pace: Pace::default(),
            grid: None,
            screens: [Shown::new()?, Shown::new()?],
            layout: Layout::default(),
            halves: Vec::new(),
            size: (0.0, 0.0),
            scale: native::scale_of(handle),
            hits: Vec::new(),
            popup: None,
            link: None,
            choices: None,
            chosen_from: (0.0, 0.0),
            pointer: None,
            pressed: None,
            drag: None,
            scrolled: (0.0, 0.0),
            can_scroll: (0.0, 0.0),
            listed: None,
            wheel: 0.0,
            has_focus: false,
            is_lit: true,
            typed_at: Instant::now(),
            composing: String::new(),
            half: None,
            is_copied: false,
            title: words::APP.into(),
            adds: 0,
            started: Instant::now(),
            turned: HashMap::new(),
            top_height: 0.0,
            fields: Vec::new(),
            after: Vec::new(),
        };
        // Here, so that a computer that cannot draw it says so before a window is there.
        window.set_up()?;
        Ok(window)
    }

    fn set_up(&mut self) -> Result<()> {
        let mut client = RECT::default();
        // SAFETY: a valid place for the result.
        unsafe { GetClientRect(self.handle, &mut client)? };
        let (width, height) = (client.right.max(1), client.bottom.max(1));
        let card = self.card.as_ref();
        let renderer = Renderer::new(self.handle, width as u32, height as u32, card)?;
        self.grid = Some(Grid::new(
            &renderer,
            &self.desk.settings.font,
            self.desk.settings.font_size,
            self.scale,
        )?);
        self.renderer = Some(renderer);
        self.size = (width as f32, height as f32);
        self.arrange();
        Ok(())
    }

    /// `None` leaves it to Windows.
    fn message(&mut self, message: u32, w: WPARAM, l: LPARAM) -> Option<LRESULT> {
        const DONE: Option<LRESULT> = Some(LRESULT(0));
        match message {
            CHANGED => self.changed(),
            WM_PAINT => {
                let mut area = PAINTSTRUCT::default();
                // SAFETY: each paired with the other; what is drawn goes another way.
                unsafe {
                    BeginPaint(self.handle, &mut area);
                    _ = EndPaint(self.handle, &area);
                }
                self.paint();
            }
            WM_SIZE => {
                if w.0 as u32 == SIZE_MINIMIZED {
                    return DONE;
                }
                let (width, height) = ((l.0 & 0xFFFF) as u32, (l.0 >> 16 & 0xFFFF) as u32);
                self.size = (width as f32, height as f32);
                if let Some(renderer) = &mut self.renderer
                    && renderer.resize(width, height).is_err()
                {
                    self.renderer = None;
                }
                self.arrange();
                // At once: the window would show the old picture at its new size.
                self.paint();
            }
            WM_GETMINMAXINFO => {
                // SAFETY: what `l` points to in this message.
                let sizes = unsafe { &mut *(l.0 as *mut MINMAXINFO) };
                sizes.ptMinTrackSize = POINT {
                    x: (SMALLEST.0 * self.scale) as i32,
                    y: (SMALLEST.1 * self.scale) as i32,
                };
            }
            WM_DPICHANGED => {
                self.scale = (w.0 & 0xFFFF) as f32 / 96.0;
                self.change_font(self.desk.settings.font_size);
                // SAFETY: what `l` points to in this message.
                self.after.push(After::Place(unsafe { *(l.0 as *const RECT) }));
            }
            WM_CLOSE => {
                self.remember();
                return None;
            }
            // Windows is shutting down, or its user signs out.
            WM_ENDSESSION => {
                self.remember();
                return None;
            }
            WM_SETFOCUS | WM_KILLFOCUS => {
                self.has_focus = message == WM_SETFOCUS;
                self.composing.clear();
                self.touch();
            }
            WM_ACTIVATE => {
                self.desk.is_active = w.0 as u32 & 0xFFFF != WA_INACTIVE;
                self.desk.tell(&self.app);
                return None;
            }
            WM_TIMER => self.tick(w.0),
            WM_NCHITTEST => return self.part_at(l),
            WM_SETCURSOR if l.0 & 0xFFFF == HTCLIENT as isize => {
                let shape = match self.pointer_shape() {
                    Pointer::Arrow => IDC_ARROW,
                    Pointer::Text => IDC_IBEAM,
                    Pointer::Hand => IDC_HAND,
                    Pointer::Resize => IDC_SIZEWE,
                    Pointer::ResizeHeight => IDC_SIZENS,
                };
                // SAFETY: a cursor of Windows' own.
                unsafe {
                    if let Ok(cursor) = LoadCursorW(None, shape) {
                        SetCursor(Some(cursor));
                    }
                }
                return Some(LRESULT(1));
            }
            WM_MOUSEMOVE => {
                let (x, y) = point(l);
                self.moved((x as f32, y as f32), false);
            }
            WM_NCMOUSEMOVE => {
                self.moved(self.to_client(point(l)), true);
                return None;
            }
            WM_MOUSELEAVE | WM_NCMOUSELEAVE => {
                self.pointer = None;
                self.link = None;
                self.redraw();
            }
            WM_LBUTTONDOWN | WM_RBUTTONDOWN | WM_MBUTTONDOWN => {
                let (x, y) = point(l);
                self.press((x as f32, y as f32), button_of(message));
            }
            WM_LBUTTONUP | WM_RBUTTONUP | WM_MBUTTONUP => {
                let (x, y) = point(l);
                self.release((x as f32, y as f32), button_of(message));
            }
            // Windows would draw its own buttons where these are.
            WM_NCLBUTTONDOWN if is_window_button(w) => {}
            WM_NCLBUTTONDBLCLK if is_window_button(w) => {}
            WM_NCLBUTTONUP if is_window_button(w) => match w.0 as u32 {
                HTMINBUTTON => self.act(Action::Minimize),
                HTMAXBUTTON => self.act(Action::Maximize),
                _ => self.act(Action::CloseWindow),
            },
            WM_NCLBUTTONDOWN => {
                self.close_menu();
                return None;
            }
            WM_CAPTURECHANGED => self.drag = None,
            WM_MOUSEWHEEL => {
                let turned = f32::from((w.0 >> 16) as i16);
                self.turned(self.to_client(point(l)), turned);
            }
            WM_COMMAND if (w.0 >> 16) as u32 == EN_CHANGE => self.redraw(),
            WM_CHAR => self.typed(w.0 as u16),
            // Without it Alt alone goes to a menu this window does not have, and takes the next key.
            WM_SYSKEYUP if w.0 as u16 == VK_MENU.0 => {}
            WM_IME_SETCONTEXT => {
                let shown = LPARAM(l.0 & !(ISC_SHOWUICOMPOSITIONWINDOW as isize));
                // SAFETY: the same message without the composition window, which is drawn here.
                return Some(unsafe { DefWindowProcW(self.handle, message, w, shown) });
            }
            WM_IME_STARTCOMPOSITION => self.place_composition(),
            WM_IME_COMPOSITION => self.compose(l.0 as u32),
            WM_IME_ENDCOMPOSITION => {
                self.composing.clear();
                self.redraw();
            }
            WM_DROPFILES => self.dropped(HDROP(w.0 as *mut _)),
            _ => return None,
        }
        DONE
    }

    // The model

    fn changed(&mut self) {
        // Before reading: what changes from here on is said anew.
        self.signal.is_posted.store(false, Ordering::Release);
        if self.signal.has_state.swap(false, Ordering::AcqRel) {
            self.follow();
        }
        self.redraw();
    }

    fn follow(&mut self) {
        let news = self.desk.follow(self.app.state());
        if news.is_elsewhere {
            self.screens.iter_mut().for_each(|shown| shown.of = None);
            if matches!(self.popup, Some(Popup::AddComputer { .. })) {
                self.popup = None;
            }
        }
        if news.is_offered {
            self.popup = Some(Popup::Offer);
        }
        if news.has_other_views {
            self.arrange();
        }
        self.go_on(news.next);
        let title = self.desk.title();
        if title != self.title {
            self.title.clone_from(&title);
            self.after.push(After::Title(title));
        }
        let mut notices = self.desk.state.notices.iter();
        let has_news = notices.any(|notice| !news.before.notices.contains(notice));
        if has_news && self.desk.settings.notifies && !self.desk.is_active {
            self.call_the_user();
        }
    }

    /// Lights up the window's button in the task bar until the user comes to the window.
    fn call_the_user(&self) {
        let flash = FLASHWINFO {
            cbSize: size_of::<FLASHWINFO>() as u32,
            hwnd: self.handle,
            dwFlags: FLASHW_TRAY | FLASHW_TIMERNOFG,
            uCount: 3,
            dwTimeout: 0,
        };
        // SAFETY: the structure is whole, and the window is this one.
        _ = unsafe { FlashWindowEx(&flash) };
    }

    /// The one in use.
    fn screen(&self) -> &Screen {
        &self.screens[self.desk.side() as usize].screen
    }

    fn read_screens(&mut self) {
        for side in Side::BOTH {
            let (app, shown) = (self.app.on(side), &mut self.screens[side as usize]);
            let open = self.desk.state.on(side).open;
            if open.is_none() || open == shown.of {
                app.draw(&mut shown.screen);
                continue;
            }
            // The old one stays until the new one is there, all at once.
            if let Ok(mut fresh) = Shown::new()
                && app.draw(&mut fresh.screen)
            {
                fresh.of = open;
                *shown = fresh;
            }
        }
    }

    // Time

    /// Something is done here: the cursor is lit, and blinks for a while.
    fn touch(&mut self) {
        self.typed_at = Instant::now();
        self.is_lit = true;
        // SAFETY: plain calls.
        unsafe {
            let pace = GetCaretBlinkTime();
            if self.desk.settings.blinks && self.has_focus && pace != u32::MAX && pace > 0 {
                SetTimer(Some(self.handle), BLINK, pace, None);
            }
        }
        self.redraw();
    }

    fn tick(&mut self, timer: usize) {
        let is_over = match timer {
            BLINK => {
                let is_over =
                    !self.desk.settings.blinks || !self.has_focus || self.typed_at.elapsed() > BLINKS_FOR;
                self.is_lit = is_over || !self.is_lit;
                is_over
            }
            COUNTDOWN => self.popup != Some(Popup::Pair),
            _ => {
                let held = match self.drag {
                    Some(Drag::Terminal(side)) => self.pointer.map(|at| (side, at)),
                    _ => None,
                };
                if let Some((side, at)) = held {
                    let area = self.text_area(side);
                    if at.1 < area.y {
                        self.app.on(side).scroll(-1);
                    } else if at.1 > area.bottom() {
                        self.app.on(side).scroll(1);
                    }
                    self.mouse(side, Press::Move, None, at);
                }
                held.is_none()
            }
        };
        if is_over {
            // SAFETY: a timer of this window.
            _ = unsafe { KillTimer(Some(self.handle), timer) };
        }
        self.redraw();
    }

    fn remember(&mut self) {
        let mut placement = WINDOWPLACEMENT {
            length: size_of::<WINDOWPLACEMENT>() as u32,
            ..Default::default()
        };
        // SAFETY: a valid place for the result.
        if !self.desk.is_bare && unsafe { GetWindowPlacement(self.handle, &mut placement) }.is_ok() {
            let rect = placement.rcNormalPosition;
            self.desk.settings.place = Some([rect.left, rect.top, rect.right, rect.bottom]);
            // SAFETY: a plain call.
            self.desk.settings.is_maximized = unsafe { IsZoomed(self.handle).as_bool() };
        }
        if let Err(error) = self.desk.settings.save() {
            eprintln!("AgentTerm: the window's settings could not be saved: {error}");
        }
    }
}
