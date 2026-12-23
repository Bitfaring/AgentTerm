//! The window: what Windows tells it, turned into what the model is asked to do.

use std::{
    cell::RefCell,
    collections::{HashMap, HashSet},
    path::{Path, PathBuf},
    rc::Rc,
    sync::{
        Arc,
        atomic::{AtomicBool, AtomicIsize, Ordering},
        mpsc::{self, Receiver},
    },
    thread,
    time::{Duration, Instant},
};

use agentterm_client::local;
use agentterm_model::{Action as Press, App, Button, Change, Modifiers, Place, Screen, State, Status};
use agentterm_protocol::{
    DeviceKind, PairingLink, SessionId, SettingsChange,
    ui::{Area, Notice, View},
};
use windows::{
    Win32::{
        Foundation::{HWND, LPARAM, LRESULT, POINT, RECT, WPARAM},
        Graphics::{Dwm::*, Gdi::*},
        System::LibraryLoader::GetModuleHandleW,
        UI::{
            Controls::{Dialogs::*, WM_MOUSELEAVE},
            HiDpi::*,
            Input::{Ime::*, KeyboardAndMouse::*},
            Shell::*,
            WindowsAndMessaging::*,
        },
    },
    core::{HSTRING, PCWSTR, PWSTR, Result, w},
};

use crate::{
    autostart,
    chrome::{self, Action, Areas, Center, Hit, Item, Layout, Painter, Pointer, Popup, icons},
    clipboard,
    draw::{Card, Pace, Rect, Renderer, monospaced},
    fields, folders,
    grid::{Grid, Over},
    host::{self, CHANNEL},
    keys::{self, Shortcut},
    manager, options,
    settings::{FONT_SIZE, Settings},
    theme,
    views::{self, Field},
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
const SCROLL_EVERY: u32 = 40;

const EDGE: f32 = 6.0;
const PADDING: f32 = 10.0;
/// Between the terminal and the right edge, where the scroll bar is.
const GUTTER: f32 = 14.0;
const SMALLEST: (f32, f32) = (480.0, 320.0);
const USUAL: (f32, f32) = (1180.0, 760.0);
const WHEEL_STEP: f32 = 120.0;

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

/// Started as soon as it can be.
#[derive(Clone, Debug, PartialEq)]
enum Wanted {
    /// A command with its title, or a shell.
    New(Option<(String, String)>),
    /// The session that is in the folder already, or a shell.
    InFolder,
}

/// What the held left button does.
#[derive(Clone, Copy, Debug, PartialEq)]
enum Drag {
    Terminal,
    /// Where on the thumb it is held.
    Scrollbar(f32),
    List,
    Right,
    Bottom,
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

struct Window {
    handle: HWND,
    app: App,
    signal: Arc<Signal>,
    state: Rc<State>,
    renderer: Option<Renderer>,
    /// What draws, once there was much to draw.
    card: Option<Card>,
    /// The card, while it is made ready, or how that failed.
    loading: Option<Receiver<Result<Card>>>,
    pace: Pace,
    grid: Option<Grid>,
    screen: Screen,
    /// The session `screen` was read from.
    screen_of: Option<SessionId>,
    settings: Settings,
    layout: Layout,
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
    wheel: f32,
    /// Whether the keys go to the terminal, and whether to anything of the window.
    has_focus: bool,
    is_active: bool,
    is_lit: bool,
    typed_at: Instant,
    composing: String,
    /// The first half of a character that comes in two messages.
    half: Option<u16>,
    is_copied: bool,
    is_full_screen: bool,
    /// Where all that is started here starts. None until one is chosen, or a session is shown.
    folder: Option<String>,
    /// What waits for a folder, or for the computer to answer.
    wanted: Option<Wanted>,
    /// The session that was on screen, and where among the tabs.
    last: Option<(SessionId, usize)>,
    title: String,
    /// How many times the dialog that adds a computer was opened.
    adds: u32,
    started: Instant,
    /// The views opened in the place of the terminal, and the one that is there now.
    opened: Vec<String>,
    center: Option<String>,
    /// How far each view is scrolled, and can be.
    turned: HashMap<String, (f32, f32)>,
    /// As high as what is in the area at the top.
    top_height: f32,
    fields: Vec<Field>,
    /// The notices the user has put away here.
    hidden: HashSet<String>,
    after: Vec<After>,
}

pub fn run() -> Result<()> {
    // SAFETY: the window's own thread, for as long as it runs.
    unsafe {
        // The manifest says it too; without one, as in a test, this does.
        _ = SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
        let module = GetModuleHandleW(None)?;
        let class = w!("AgentTermWindow");
        RegisterClassExW(&WNDCLASSEXW {
            cbSize: size_of::<WNDCLASSEXW>() as u32,
            lpfnWndProc: Some(procedure),
            hInstance: module.into(),
            hIcon: LoadIconW(Some(module.into()), PCWSTR(ICON as *const u16)).unwrap_or_default(),
            lpszClassName: class,
            ..Default::default()
        });
        let folder = local::folder(CHANNEL).map_err(|error| failed(&error.to_string()))?;
        let settings = Settings::load(folder.join("window.json"));
        let handle = CreateWindowExW(
            WINDOW_EX_STYLE(0),
            class,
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

        let show = place(handle, &settings);
        let window = Window::new(handle, folder.join("app"), settings)?;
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

pub fn failed(text: &str) -> windows::core::Error {
    windows::core::Error::new(windows::Win32::Foundation::E_FAIL, text)
}

/// Puts the window where it was, when a screen is still there.
fn place(handle: HWND, settings: &Settings) -> SHOW_WINDOW_CMD {
    // SAFETY: plain calls about a window that is there.
    unsafe {
        let mut wanted = settings.place.map(|[left, top, right, bottom]| RECT {
            left,
            top,
            right,
            bottom,
        });
        if let Some(rect) = &wanted
            && MonitorFromRect(rect, MONITOR_DEFAULTTONULL).is_invalid()
        {
            wanted = None;
        }
        let rect = wanted.unwrap_or_else(|| {
            let monitor = MonitorFromWindow(handle, MONITOR_DEFAULTTONEAREST);
            let mut info = MONITORINFO {
                cbSize: size_of::<MONITORINFO>() as u32,
                ..Default::default()
            };
            _ = GetMonitorInfoW(monitor, &mut info);
            let (work, scale) = (info.rcWork, scale_of(handle));
            let (room_x, room_y) = (work.right - work.left, work.bottom - work.top);
            let width = ((USUAL.0 * scale) as i32).min(room_x * 9 / 10);
            let height = ((USUAL.1 * scale) as i32).min(room_y * 9 / 10);
            let (left, top) = (work.left + (room_x - width) / 2, work.top + (room_y - height) / 2);
            RECT {
                left,
                top,
                right: left + width,
                bottom: top + height,
            }
        });
        move_to(handle, rect, SWP_FRAMECHANGED);
        if settings.is_maximized && wanted.is_some() {
            SW_SHOWMAXIMIZED
        } else {
            SW_SHOWNORMAL
        }
    }
}

fn move_to(handle: HWND, rect: RECT, flags: SET_WINDOW_POS_FLAGS) {
    let (width, height) = (rect.right - rect.left, rect.bottom - rect.top);
    let flags = flags | SWP_NOZORDER | SWP_NOACTIVATE;
    // SAFETY: a plain call.
    _ = unsafe { SetWindowPos(handle, None, rect.left, rect.top, width, height, flags) };
}

fn scale_of(handle: HWND) -> f32 {
    // SAFETY: a plain call; 0 for a window that is gone.
    unsafe { GetDpiForWindow(handle) }.max(96) as f32 / 96.0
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
                After::Place(rect) => move_to(handle, rect, SWP_FRAMECHANGED),
                After::Title(title) => _ = SetWindowTextW(handle, &HSTRING::from(title)),
                After::FullScreen(is_full) => full_screen(handle, is_full),
                After::Fields(wanted, size) => {
                    fields::arrange(handle, wanted, size);
                    // What is drawn may depend on what is written in them.
                    _ = InvalidateRect(Some(handle), None, false);
                }
                After::Focus => _ = SetFocus(Some(handle)),
                After::ChooseFolder(first) => choose_folder(handle, first.as_deref()),
                After::ChoosePluginFile => {
                    if let Some(file) = choose_plugin_file(handle) {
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
        Ok(None) => window.wanted = None,
        Err(error) => window.app.say(&error.message()),
    });
}

fn choose_plugin_file(handle: HWND) -> Option<String> {
    let mut path = vec![0u16; 4096];
    let filter: Vec<u16> = format!("{}\0*.wasm\0\0", words::PLUGIN_FILES)
        .encode_utf16()
        .collect();
    let mut dialog = OPENFILENAMEW {
        lStructSize: size_of::<OPENFILENAMEW>() as u32,
        hwndOwner: handle,
        lpstrFilter: PCWSTR(filter.as_ptr()),
        lpstrFile: PWSTR(path.as_mut_ptr()),
        nMaxFile: path.len() as u32,
        Flags: OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR | OFN_HIDEREADONLY,
        ..Default::default()
    };
    // SAFETY: the texts stay as long as the dialog does, and the path has the room it is said to.
    if !unsafe { GetOpenFileNameW(&mut dialog) }.as_bool() {
        return None;
    }
    let end = path.iter().position(|unit| *unit == 0)?;
    Some(String::from_utf16_lossy(&path[..end]))
}

fn full_screen(handle: HWND, is_full: bool) {
    thread_local! {
        static BEFORE: RefCell<WINDOWPLACEMENT> = RefCell::default();
    }
    // SAFETY: plain calls about a window that is there, with valid places for the results.
    unsafe {
        if !is_full {
            SetWindowLongPtrW(handle, GWL_STYLE, (USUAL_STYLE | WS_VISIBLE).0 as isize);
            _ = BEFORE.with_borrow(|before| SetWindowPlacement(handle, before));
            let flags = SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_FRAMECHANGED;
            _ = SetWindowPos(handle, None, 0, 0, 0, 0, flags);
            return;
        }
        let mut before = WINDOWPLACEMENT {
            length: size_of::<WINDOWPLACEMENT>() as u32,
            ..Default::default()
        };
        _ = GetWindowPlacement(handle, &mut before);
        BEFORE.with_borrow_mut(|kept| *kept = before);
        let mut info = MONITORINFO {
            cbSize: size_of::<MONITORINFO>() as u32,
            ..Default::default()
        };
        _ = GetMonitorInfoW(MonitorFromWindow(handle, MONITOR_DEFAULTTONEAREST), &mut info);
        SetWindowLongPtrW(
            handle,
            GWL_STYLE,
            (WS_POPUP | WS_CLIPCHILDREN | WS_VISIBLE).0 as isize,
        );
        move_to(handle, info.rcMonitor, SWP_FRAMECHANGED);
    }
}

extern "system" fn procedure(handle: HWND, message: u32, w: WPARAM, l: LPARAM) -> LRESULT {
    // SAFETY: Windows' own values, passed on or read as the message says they are.
    unsafe {
        match message {
            // Before there is a window, and while one is borrowed.
            WM_NCCALCSIZE if w.0 != 0 => return frame(handle, w, l),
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

/// The whole window is the program's but for the borders Windows resizes it by, which are not seen.
unsafe fn frame(handle: HWND, w: WPARAM, l: LPARAM) -> LRESULT {
    // SAFETY: with a `w` that is not 0 this is what `l` points to.
    unsafe {
        let sizes = l.0 as *mut NCCALCSIZE_PARAMS;
        let top = (*sizes).rgrc[0].top;
        let answer = DefWindowProcW(handle, WM_NCCALCSIZE, w, l);
        if answer.0 != 0 {
            return answer;
        }
        // A maximized window hangs over the edges of the screen by its border.
        let over = if IsZoomed(handle).as_bool() {
            let dpi = GetDpiForWindow(handle);
            GetSystemMetricsForDpi(SM_CYSIZEFRAME, dpi) + GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi)
        } else {
            0
        };
        (*sizes).rgrc[0].top = top + over;
    }
    LRESULT(0)
}

fn point(l: LPARAM) -> (i32, i32) {
    (i32::from(l.0 as i16), i32::from((l.0 >> 16) as i16))
}

impl Window {
    fn new(handle: HWND, folder: PathBuf, settings: Settings) -> Result<Self> {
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
        app.connect(App::HERE);
        let mut window = Self {
            handle,
            state: Rc::new(app.state()),
            app,
            signal,
            renderer: None,
            card: None,
            loading: None,
            pace: Pace::default(),
            grid: None,
            screen: Screen::new().map_err(|error| failed(&error.to_string()))?,
            screen_of: None,
            settings,
            layout: Layout::default(),
            size: (0.0, 0.0),
            scale: scale_of(handle),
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
            wheel: 0.0,
            has_focus: false,
            is_active: false,
            is_lit: true,
            typed_at: Instant::now(),
            composing: String::new(),
            half: None,
            is_copied: false,
            is_full_screen: false,
            folder: None,
            wanted: None,
            last: None,
            title: words::APP.into(),
            adds: 0,
            started: Instant::now(),
            opened: Vec::new(),
            center: None,
            turned: HashMap::new(),
            top_height: 0.0,
            fields: Vec::new(),
            hidden: HashSet::new(),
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
            &self.settings.font,
            self.settings.font_size,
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
                self.change_font(self.settings.font_size);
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
                self.is_active = w.0 as u32 & 0xFFFF != WA_INACTIVE;
                self.tell_what_is_seen();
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
            let before = std::mem::replace(&mut self.state, Rc::new(self.app.state()));
            if self.state.current != before.current {
                self.folder = None;
                self.wanted = None;
                self.last = None;
                self.screen_of = None;
                if matches!(self.popup, Some(Popup::AddComputer { .. })) {
                    self.popup = None;
                }
            }
            self.follow();
            self.follow_views(&before);
            let is_news = |notice: &Notice| !before.notices.contains(notice);
            if self.settings.flashes && !self.is_active && self.state.notices.iter().any(is_news) {
                self.call_the_user();
            }
        }
        self.redraw();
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

    /// Opens what should be on screen after a change.
    fn follow(&mut self) {
        let state = self.state.clone();
        if state.status == Status::Connected && self.folder.is_some() && self.wanted.is_some() {
            self.start_wanted();
        } else if let (None, None, Some((ended, place))) = (state.open, state.opening, self.last)
            && !state.sessions.iter().any(|session| session.id == ended)
        {
            self.last = None;
            let next = state.sessions.get(place).or(state.sessions.last());
            if let Some(next) = next {
                self.app.open(next.id);
            }
        }
        if let Some(open) = state.open {
            let place = state.sessions.iter().position(|session| session.id == open);
            self.last = place.map(|place| (open, place)).or(self.last);
        }
        let shown = state
            .sessions
            .iter()
            .find(|session| state.open == Some(session.id));
        let title = shown.map_or(words::APP.into(), |session| {
            format!("{} – {}", session.title, words::APP)
        });
        if title != self.title {
            self.title.clone_from(&title);
            self.after.push(After::Title(title));
        }
    }

    fn start_wanted(&mut self) {
        let Some(folder) = self.folder.clone() else {
            return;
        };
        match self.wanted.take() {
            None => {}
            Some(Wanted::New(launcher)) => {
                let (command, title) = launcher.unzip();
                self.app
                    .create(command.as_deref(), title.as_deref(), Some(&folder));
            }
            Some(Wanted::InFolder) => {
                let mut sessions = self.state.sessions.iter().rev();
                match sessions.find(|session| folders::is_same(&session.cwd, &folder)) {
                    Some(session) => self.act(Action::Open(session.id)),
                    None => self.app.create(None, None, Some(&folder)),
                }
            }
        }
    }

    /// Now when there is a folder and the computer answers, and once there is otherwise.
    fn start(&mut self, wanted: Wanted) {
        self.wanted = Some(wanted);
        if self.folder.is_none() {
            self.act(Action::ChooseFolder);
        } else if self.state.status == Status::Connected {
            self.start_wanted();
        }
    }

    /// Puts right what the window remembers of views, once there are others.
    fn follow_views(&mut self, before: &State) {
        let state = self.state.clone();
        if state.offered.is_some() && state.offered != before.offered {
            self.popup = Some(Popup::Offer);
        }
        if state.status == Status::Connected {
            let settings = &self.settings;
            let center = views::views_in(&state, settings, Area::Center);
            self.opened.retain(|id| center.iter().any(|view| view.id == *id));
        }
        if self.center.as_ref().is_some_and(|id| !self.opened.contains(id)) {
            self.center = None;
        }
        if state.revealed != before.revealed
            && let Some((_, view)) = &state.revealed
        {
            self.show_view(view);
        }
        if state.views != before.views || state.current != before.current {
            self.arrange();
        }
    }

    fn view(&self, id: &str) -> Option<&View> {
        self.state.views.iter().find(|view| view.id == id)
    }

    /// Where it is, and nothing else in an area that has room for one.
    fn show_view(&mut self, id: &str) {
        let Some(area) = self.view(id).map(|view| views::area_of(view, &self.settings)) else {
            return;
        };
        match area {
            Area::Left => {
                self.settings.is_list_open = true;
                self.settings.shown.insert(area, id.into());
                self.scrolled.0 = 0.0;
            }
            Area::Right => {
                self.settings.is_panel_open = true;
                self.settings.shown.insert(area, id.into());
            }
            Area::Center => {
                if !self.opened.iter().any(|known| known == id) {
                    self.opened.push(id.into());
                }
                self.center = Some(id.into());
            }
            _ => _ = self.settings.shown.insert(area, id.into()),
        }
        self.arrange();
    }

    fn hide_view(&mut self, id: &str) {
        let is_shown = |area| {
            let shown = views::shown_in(&self.state, &self.settings, area);
            shown.is_some_and(|view| view.id == id)
        };
        // They remember what they showed, for when they are opened again.
        let (is_in_list, is_in_panel) = (is_shown(Area::Left), is_shown(Area::Right));
        self.settings.is_list_open &= !is_in_list;
        self.settings.is_panel_open &= !is_in_panel;
        self.settings
            .shown
            .retain(|area, shown| matches!(area, Area::Left | Area::Right) || shown != id);
        self.opened.retain(|known| known != id);
        if self.center.as_deref() == Some(id) {
            self.center = None;
        }
        self.arrange();
    }

    /// The session on screen is seen only when no view is in its place.
    fn tell_what_is_seen(&self) {
        self.app.set_in_front(self.is_active && self.center.is_none());
    }

    fn read_screen(&mut self) {
        let open = self.state.open;
        if open.is_none() || open == self.screen_of {
            self.app.draw(&mut self.screen);
            return;
        }
        // The old one stays until the new one is there, all at once.
        if let Ok(mut fresh) = Screen::new()
            && self.app.draw(&mut fresh)
        {
            self.screen = fresh;
            self.screen_of = open;
        }
    }

    // Drawing

    fn redraw(&self) {
        // SAFETY: a plain call.
        unsafe { _ = InvalidateRect(Some(self.handle), None, false) };
    }

    fn arrange(&mut self) {
        let (width, height) = self.size;
        let state = self.state.clone();
        let shown = |area| views::shown_in(&state, &self.settings, area).map(|view| view.id.clone());
        let is_there = |view: &Option<String>, size: f32| if view.is_some() { size } else { 0.0 };
        let (top, right, bottom) = (shown(Area::Top), shown(Area::Right), shown(Area::Bottom));
        let areas = Areas {
            // Until it was drawn once nobody knows how high it is.
            top: is_there(&top, self.top_height.max(1.0)),
            left: if self.settings.is_list_open {
                self.settings.list_width
            } else {
                0.0
            },
            right: is_there(&right, self.settings.right_width),
            bottom: is_there(&bottom, self.settings.bottom_height),
        };
        self.layout = Layout::new(width, height, self.scale, areas, self.is_full_screen);
        let mut seen: Vec<String> = Vec::new();
        if !self.is_full_screen {
            let left = shown(Area::Left);
            seen.extend([top, right, bottom, left].into_iter().flatten());
        }
        seen.extend(self.center.clone());
        self.app.show_views(&seen);
        self.tell_what_is_seen();
        let Some(grid) = &self.grid else { return };
        let area = self.text_area();
        let count = |room: f32, size: f32| (room / size).floor().max(1.0) as i64;
        self.app
            .resize(count(area.w, grid.cell_width), count(area.h, grid.cell_height));
    }

    fn px(&self, size: f32) -> f32 {
        (size * self.scale).round()
    }

    /// Where the terminal's cells are.
    fn text_area(&self) -> Rect {
        let area = self.layout.terminal;
        let (left, top) = (self.px(PADDING), self.px(PADDING * 0.8));
        Rect::new(
            area.x + left,
            area.y + top,
            (area.w - left - self.px(GUTTER)).max(1.0),
            (area.h - top - self.px(4.0)).max(1.0),
        )
    }

    /// Where the first cell is. A session that has another window's size may not fit in this one:
    /// then it is moved up as far as the cursor needs.
    fn origin(&self) -> (f32, f32) {
        let area = self.text_area();
        let (Some(grid), Some(cursor)) = (&self.grid, self.screen.cursor) else {
            return (area.x, area.y);
        };
        let needed = f32::from(cursor.y + 1) * grid.cell_height;
        let rows = ((needed - area.h) / grid.cell_height).max(0.0).ceil();
        (area.x, area.y - rows * grid.cell_height)
    }

    fn paint(&mut self) {
        self.take_card();
        if self.renderer.is_none()
            && let Err(error) = self.set_up()
        {
            eprintln!("AgentTerm: the window cannot be drawn: {error}");
            // Without the card it still can.
            if self.card.take().is_some() {
                self.redraw();
            }
            return;
        }
        self.read_screen();
        match self.draw() {
            Ok(true) => {
                if self.loading.is_none() && self.pace.is_much(Instant::now()) {
                    self.load_card();
                }
            }
            // Anew with the next picture, and with the card once there is much to draw again.
            Ok(false) => {
                (self.renderer, self.card, self.loading) = (None, None, None);
                self.pace = Pace::default();
                self.redraw();
            }
            Err(error) => {
                eprintln!("AgentTerm: a picture could not be drawn: {error}");
                self.renderer = None;
            }
        }
    }

    fn load_card(&mut self) {
        let (sender, receiver) = mpsc::channel();
        let signal = self.signal.clone();
        self.loading = Some(receiver);
        thread::spawn(move || {
            _ = sender.send(Card::load());
            signal.say(Change::Screen);
        });
    }

    /// Goes over to the card as soon as it is ready.
    fn take_card(&mut self) {
        // It stays when there is no card, so that none is looked for again.
        let Some(Ok(loaded)) = self.loading.as_ref().map(Receiver::try_recv) else {
            return;
        };
        match loaded {
            Ok(card) => (self.card, self.renderer) = (Some(card), None),
            Err(error) => eprintln!("AgentTerm: there is no graphics card to draw with: {error}"),
        }
    }

    fn draw(&mut self) -> Result<bool> {
        let (Some(renderer), Some(grid)) = (&self.renderer, &self.grid) else {
            return Ok(true);
        };
        let state = self.state.clone();
        let window = Rect::new(0.0, 0.0, self.size.0, self.size.1);
        let at = self.origin();
        let is_shown = self.center.is_none()
            && (state.open.is_some() && self.screen_of.is_some() || state.opening.is_some());
        let center = Center {
            views: self.opened.iter().filter_map(|id| self.view(id)).collect(),
            shown: self.center.as_deref(),
        };
        let mut turned = Vec::new();
        let mut hits = Vec::with_capacity(self.hits.len());
        renderer.begin(theme::TERMINAL);
        let mut painter = Painter {
            to: renderer,
            hits: &mut hits,
            pointer: self.pointer,
            scale: self.scale,
            is_live: self.popup.is_none(),
            fields: Vec::new(),
            tip: None,
        };
        if is_shown {
            painter.hit(self.layout.terminal, Action::Terminal);
            renderer.clip(self.layout.terminal);
            let over = Over {
                has_focus: self.has_focus && self.popup.is_none(),
                is_lit: self.is_lit,
                composing: &self.composing,
            };
            grid.draw(renderer, &self.screen, at, &over)?;
            renderer.unclip();
            if let Some((track, thumb)) = self.scrollbar() {
                let is_wide = self.drag.is_some_and(|drag| matches!(drag, Drag::Scrollbar(_)))
                    || self.pointer.is_some_and(|pointer| track.contains(pointer));
                let width = painter.px(if is_wide { 8.0 } else { 4.0 });
                let bar = Rect::new(track.right() - width - painter.px(3.0), thumb.y, width, thumb.h);
                let color = theme::DIM.faded(if is_wide { 0.7 } else { 0.35 });
                renderer.round(bar, width / 2.0, color);
                painter.hit(track, Action::Scrollbar);
            }
            if let Some(name) = &state.used_by {
                chrome::used_by(&mut painter, name, self.layout.terminal);
            }
        } else if let Some(view) = &self.center {
            painter.hit(self.layout.terminal, Action::Nothing);
            let scrolled = self.scrolled_to(view);
            turned.push((
                view.clone(),
                views::page(&mut painter, &state, view, self.layout.terminal, scrolled),
            ));
        } else if self.folder.is_none() {
            folders::page(&mut painter, &state, &self.settings, self.layout.terminal);
        } else {
            chrome::start_page(&mut painter, &state, self.layout.terminal);
        }
        if !self.is_full_screen {
            // SAFETY: a plain call.
            let is_maximized = unsafe { IsZoomed(self.handle).as_bool() };
            chrome::title_bar(
                &mut painter,
                &state,
                &self.settings,
                self.folder.as_deref(),
                self.layout.title,
                is_maximized,
            );
            chrome::places(&mut painter, &state, &self.settings, self.layout.places);
            chrome::tabs(&mut painter, &state, self.layout.tabs, &center);
            let rows = self.screen.cells.len() / usize::from(self.screen.cols.max(1));
            let size = is_shown.then_some((self.screen.cols, rows));
            chrome::status_bar(
                &mut painter,
                &state,
                &self.settings,
                self.layout.status,
                &center,
                size,
            );
            self.panels(&mut painter, &state, &mut turned);
            if self.settings.is_list_open {
                let scrolled = self.scrolled.0;
                self.can_scroll.0 =
                    chrome::list(&mut painter, &state, &self.settings, self.layout.list, scrolled);
            }
        }
        let shown = state.open.filter(|_| self.is_active && self.center.is_none());
        let is_card = |notice: &&Notice| {
            let is_elsewhere = notice.session.is_none() || notice.session != shown;
            let is_told_by_its_tab = !notice.is_question && notice.session.is_some();
            is_elsewhere && !is_told_by_its_tab && !self.hidden.contains(&notice.id)
        };
        let mut free = self.layout.terminal;
        let cards = state.notices.iter().filter(is_card);
        free.h = manager::notices(&mut painter, cards, free) + painter.px(12.0) - free.y;
        painter.is_live = self.choices.is_none();
        match &self.popup {
            None => {}
            Some(Popup::Menu { at, items }) => {
                _ = chrome::menu(&mut painter, *at, items, window, 0.0);
            }
            Some(Popup::Pair) => chrome::pair(&mut painter, window, &state, self.is_copied),
            Some(Popup::AddComputer { link, time }) => {
                chrome::add_computer(&mut painter, window, &state, link, *time);
            }
            Some(Popup::Ask {
                title,
                text,
                yes,
                action,
            }) => chrome::ask(&mut painter, window, title, text, yes, action),
            Some(Popup::Folders) => {
                let mut known = state.computers.iter();
                let computer = known.find(|known| state.current.as_ref() == Some(&known.id));
                let name = computer.map_or("", |computer| &computer.name);
                let listing = state.listing.as_ref();
                self.can_scroll.1 = folders::browse(&mut painter, window, listing, name, self.scrolled.1);
            }
            Some(Popup::Options) => {
                self.can_scroll.1 =
                    options::options(&mut painter, window, &state, &self.settings, self.scrolled.1);
            }
            Some(Popup::Plugins) => {
                self.can_scroll.1 = manager::plugins(&mut painter, window, &state, self.scrolled.1);
            }
            Some(Popup::Offer) => {
                if let Some(plugin) = &state.offered {
                    manager::offer(&mut painter, window, plugin);
                }
            }
        }
        painter.is_live = true;
        if let Some((at, items)) = &self.choices {
            self.chosen_from.1 = chrome::menu(&mut painter, *at, items, window, self.chosen_from.0);
        }
        // Over a dialog too: it may say why what was asked for there cannot be.
        if let Some(text) = &state.message {
            chrome::message(&mut painter, text, free, window);
        }
        if let (Some(link), Some(at)) = (&self.link, self.pointer) {
            let side = painter.px(12.0);
            painter.explain(
                Rect::new(at.0 - side, at.1 - side, side * 2.0, side * 2.0),
                &words::open_link(link),
            );
        }
        chrome::tip(&mut painter, window);
        let fields = std::mem::take(&mut painter.fields);
        self.scrolled.0 = self.scrolled.0.min(self.can_scroll.0);
        self.scrolled.1 = self.scrolled.1.min(self.can_scroll.1);
        self.hits = hits;
        let is_drawn = renderer.end();
        self.fit_top(&turned);
        for (view, over) in turned {
            let place = self.turned.entry(view).or_default();
            let most = over.max(0.0);
            *place = (place.0.min(most), most);
        }
        if fields != self.fields {
            self.fields.clone_from(&fields);
            self.after.push(After::Fields(fields, 13.0 * self.scale));
        }
        is_drawn
    }

    /// The area at the top is as high as what is in it, which is known once that is drawn.
    fn fit_top(&mut self, turned: &[(String, f32)]) {
        let (state, area) = (self.state.clone(), self.layout.top);
        let Some(shown) = views::shown_in(&state, &self.settings, Area::Top) else {
            return;
        };
        let over = turned.iter().find(|(view, _)| *view == shown.id);
        let is_known = state.contents.contains_key(&shown.id);
        if let Some((_, over)) = over.filter(|_| is_known) {
            let wanted = area.h + over;
            if (wanted - self.top_height).abs() >= 1.0 {
                self.top_height = wanted;
                self.arrange();
                self.redraw();
            }
        }
    }

    fn scrolled_to(&self, view: &str) -> f32 {
        self.turned.get(view).map_or(0.0, |(scrolled, _)| *scrolled)
    }

    /// The areas around the terminal that a view was put in.
    fn panels(&self, painter: &mut Painter, state: &State, turned: &mut Vec<(String, f32)>) {
        let line = painter.px(1.0);
        let grip = painter.px(3.0);
        for (area, rect) in [
            (Area::Top, self.layout.top),
            (Area::Bottom, self.layout.bottom),
            (Area::Right, self.layout.right),
        ] {
            let Some(shown) = views::shown_in(state, &self.settings, area).filter(|_| rect.h > 0.0) else {
                continue;
            };
            let scrolled = self.scrolled_to(&shown.id);
            let all = views::views_in(state, &self.settings, area);
            let over = views::panel(painter, state, &all, shown, rect, scrolled);
            turned.push((shown.id.clone(), over));
            let edge = match area {
                Area::Top => Rect::new(rect.x, rect.bottom() - line, rect.w, line),
                Area::Right => Rect::new(rect.x, rect.y, line, rect.h),
                _ => Rect::new(rect.x, rect.y, rect.w, line),
            };
            painter.to.fill(edge, theme::EDGE);
            match area {
                Area::Right => painter.hit(edge.inset(-grip, 0.0), Action::RightEdge),
                Area::Bottom => painter.hit(edge.inset(0.0, -grip), Action::BottomEdge),
                _ => {}
            }
        }
    }

    /// The whole of it and the thumb, when there is something to scroll to.
    fn scrollbar(&self) -> Option<(Rect, Rect)> {
        let scroll = self.screen.scroll;
        if scroll.total <= scroll.in_view || scroll.in_view == 0 {
            return None;
        }
        let area = self.layout.terminal;
        let width = self.px(GUTTER);
        let track = Rect::new(area.right() - width, area.y, width, area.h);
        let part = |rows: u64| rows as f32 / scroll.total as f32;
        let height = (track.h * part(scroll.in_view)).max(self.px(28.0));
        let most = scroll.total - scroll.in_view;
        let y = track.y + (track.h - height) * (scroll.above as f32 / most as f32);
        Some((track, Rect::new(track.x, y, width, height)))
    }

    fn scroll_to(&self, y: f32, held: f32) {
        let Some((track, thumb)) = self.scrollbar() else {
            return;
        };
        let scroll = self.screen.scroll;
        let part = ((y - held - track.y) / (track.h - thumb.h).max(1.0)).clamp(0.0, 1.0);
        let wanted = part * (scroll.total - scroll.in_view) as f32;
        let lines = wanted.round() as isize - scroll.above as isize;
        if lines != 0 {
            self.app.scroll(lines);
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
            if self.settings.blinks && self.has_focus && pace != u32::MAX && pace > 0 {
                SetTimer(Some(self.handle), BLINK, pace, None);
            }
        }
        self.redraw();
    }

    fn tick(&mut self, timer: usize) {
        let is_over = match timer {
            BLINK => {
                let is_over =
                    !self.settings.blinks || !self.has_focus || self.typed_at.elapsed() > BLINKS_FOR;
                self.is_lit = is_over || !self.is_lit;
                is_over
            }
            COUNTDOWN => self.popup != Some(Popup::Pair),
            _ => {
                let place = self.pointer.filter(|_| self.drag == Some(Drag::Terminal));
                let area = self.text_area();
                match place {
                    Some(at) if at.1 < area.y => self.app.scroll(-1),
                    Some(at) if at.1 > area.bottom() => self.app.scroll(1),
                    _ => {}
                }
                if let Some(at) = place {
                    self.mouse(Press::Move, None, at);
                }
                place.is_none()
            }
        };
        if is_over {
            // SAFETY: a timer of this window.
            _ = unsafe { KillTimer(Some(self.handle), timer) };
        }
        self.redraw();
    }

    // The mouse

    fn to_client(&self, (x, y): (i32, i32)) -> (f32, f32) {
        let mut point = POINT { x, y };
        // SAFETY: a valid place for the result.
        unsafe { _ = ScreenToClient(self.handle, &mut point) };
        (point.x as f32, point.y as f32)
    }

    fn hit_at(&self, at: (f32, f32)) -> Option<&Hit> {
        self.hits.iter().rev().find(|hit| hit.rect.contains(at))
    }

    /// What of a window is where the pointer is, for Windows to move and resize it by.
    fn part_at(&self, l: LPARAM) -> Option<LRESULT> {
        // SAFETY: the same question to Windows, which knows its own borders.
        let part = unsafe { DefWindowProcW(self.handle, WM_NCHITTEST, WPARAM(0), l) };
        if part.0 as u32 != HTCLIENT || self.is_full_screen {
            return Some(part);
        }
        let at = self.to_client(point(l));
        // SAFETY: a plain call.
        let is_maximized = unsafe { IsZoomed(self.handle).as_bool() };
        if !is_maximized && at.1 < self.px(EDGE) {
            return Some(LRESULT(HTTOP as isize));
        }
        let found = match self.hit_at(at).map(|hit| &hit.action) {
            Some(Action::Minimize) => HTMINBUTTON,
            Some(Action::Maximize) => HTMAXBUTTON,
            Some(Action::CloseWindow) => HTCLOSE,
            None | Some(Action::Nothing | Action::ClosePopup)
                if at.1 < self.layout.title.h && !matches!(self.popup, Some(Popup::Menu { .. })) =>
            {
                HTCAPTION
            }
            _ => HTCLIENT,
        };
        Some(LRESULT(found as isize))
    }

    fn pointer_shape(&self) -> Pointer {
        match self.drag {
            Some(Drag::List | Drag::Right) => return Pointer::Resize,
            Some(Drag::Bottom) => return Pointer::ResizeHeight,
            _ => {}
        }
        let found = self.pointer.and_then(|at| self.hit_at(at));
        match found.map(|hit| &hit.action) {
            Some(Action::Terminal) if self.link.is_some() => Pointer::Hand,
            Some(Action::Terminal) => Pointer::Text,
            Some(Action::ListEdge | Action::RightEdge) => Pointer::Resize,
            Some(Action::BottomEdge) => Pointer::ResizeHeight,
            _ => Pointer::Arrow,
        }
    }

    fn place(&self, at: (f32, f32)) -> Option<Place> {
        let (grid, origin) = (self.grid.as_ref()?, self.origin());
        Some(Place {
            x: f64::from(at.0 - origin.0),
            y: f64::from(at.1 - origin.1),
            cell_width: f64::from(grid.cell_width),
            cell_height: f64::from(grid.cell_height),
        })
    }

    fn mouse(&self, action: Press, button: Option<Button>, at: (f32, f32)) {
        if let Some(place) = self.place(at) {
            self.app
                .mouse(action, button, place, keys::modifiers(), self.started.elapsed());
        }
    }

    fn moved(&mut self, at: (f32, f32), is_outside: bool) {
        let before = self.pointer.replace(at);
        if before.is_none() || is_outside {
            let mut wanted = TRACKMOUSEEVENT {
                cbSize: size_of::<TRACKMOUSEEVENT>() as u32,
                dwFlags: if is_outside {
                    TME_LEAVE | TME_NONCLIENT
                } else {
                    TME_LEAVE
                },
                hwndTrack: self.handle,
                dwHoverTime: 0,
            };
            // SAFETY: as Windows wants it.
            _ = unsafe { TrackMouseEvent(&mut wanted) };
        }
        match self.drag {
            Some(Drag::Terminal) => return self.mouse(Press::Move, None, at),
            Some(Drag::Scrollbar(held)) => return self.scroll_to(at.1, held),
            Some(Drag::List) => {
                let width = (at.0 - self.layout.list.x) / self.scale;
                self.settings.set_list_width(width);
                self.arrange();
                return self.redraw();
            }
            Some(Drag::Right) => {
                let width = (self.size.0 - at.0) / self.scale;
                self.settings.set_right_width(width);
                self.arrange();
                return self.redraw();
            }
            Some(Drag::Bottom) => {
                let height = (self.layout.status.y - at.1) / self.scale;
                self.settings.set_bottom_height(height);
                self.arrange();
                return self.redraw();
            }
            None => {}
        }
        let link = self.link_under(at);
        if link != self.link {
            self.link = link;
            self.redraw();
        }
        let found = self.hit_at(at).cloned();
        if found.as_ref().map(|hit| &hit.action) == Some(&Action::Terminal) {
            self.mouse(Press::Move, None, at);
        }
        let old = before.and_then(|before| self.hit_at(before)).cloned();
        if old != found {
            self.redraw();
        }
    }

    fn press(&mut self, at: (f32, f32), button: Button) {
        self.pointer = Some(at);
        if !self.has_focus {
            self.after.push(After::Focus);
        }
        let Some(hit) = self.hit_at(at).cloned() else {
            return;
        };
        if button == Button::Right
            && let Action::ShowView(view) | Action::HideView(view) = hit.action
        {
            return self.act(Action::ShowViewMenu(view));
        }
        if button == Button::Middle
            && let Action::Open(session) = hit.action
        {
            return self.act(Action::AskEnd(session));
        }
        match hit.action {
            Action::Terminal => {
                self.touch();
                if button == Button::Left
                    && let Some(link) = self.link_under(at)
                {
                    return self.browse(&link);
                }
                if button != Button::Left && !self.wants_mouse() {
                    return if button == Button::Right {
                        self.copy_or_paste();
                    };
                }
                self.mouse(Press::Press, Some(button), at);
                if button == Button::Left {
                    self.hold(Drag::Terminal);
                    // SAFETY: a timer of this window.
                    unsafe { SetTimer(Some(self.handle), SCROLL, SCROLL_EVERY, None) };
                }
            }
            _ if button != Button::Left => {}
            Action::Scrollbar => {
                if let Some((_, thumb)) = self.scrollbar() {
                    let held = if thumb.contains(at) {
                        at.1 - thumb.y
                    } else {
                        thumb.h / 2.0
                    };
                    self.hold(Drag::Scrollbar(held));
                    self.scroll_to(at.1, held);
                }
            }
            Action::ListEdge => self.hold(Drag::List),
            Action::RightEdge => self.hold(Drag::Right),
            Action::BottomEdge => self.hold(Drag::Bottom),
            // A tab is there on the press, as everywhere; a button does its work on the release.
            Action::Open(_) | Action::ClosePopup if hit.rect.contains(at) => self.act(hit.action),
            action => self.pressed = Some(action),
        }
    }

    fn hold(&mut self, drag: Drag) {
        self.drag = Some(drag);
        // SAFETY: a plain call.
        unsafe { SetCapture(self.handle) };
    }

    fn release(&mut self, at: (f32, f32), button: Button) {
        if button != Button::Left {
            if self.wants_mouse() {
                self.mouse(Press::Release, Some(button), at);
            }
            return;
        }
        if let Some(drag) = self.drag.take() {
            if drag == Drag::Terminal {
                self.mouse(Press::Release, Some(button), at);
            }
            // SAFETY: a plain call.
            _ = unsafe { ReleaseCapture() };
            return self.redraw();
        }
        let pressed = self.pressed.take();
        let found = self.hit_at(at).map(|hit| hit.action.clone());
        if let Some(action) = pressed.filter(|action| found.as_ref() == Some(action)) {
            self.act(action);
        }
    }

    /// `link` is of the web: anything else Windows would run.
    fn browse(&self, link: &str) {
        let (verb, wide) = (w!("open"), HSTRING::from(link));
        // SAFETY: a plain call; Windows opens the user's browser.
        let done = unsafe { ShellExecuteW(Some(self.handle), verb, &wide, None, None, SW_SHOWNORMAL) };
        // As it says a failure, for want of anything better.
        if done.0 as usize <= 32 {
            self.app.say(&words::no_browser(link));
        }
    }

    /// The one in the terminal under the pointer, while Control is held.
    fn link_under(&self, at: (f32, f32)) -> Option<String> {
        if !keys::modifiers().control || self.hit_at(at)?.action != Action::Terminal {
            return None;
        }
        self.app.link_at(self.place(at)?)
    }

    fn wants_mouse(&self) -> bool {
        self.app.wants_mouse() && !keys::modifiers().shift
    }

    fn turned(&mut self, at: (f32, f32), turned: f32) {
        let modifiers = keys::modifiers();
        if modifiers.control {
            let step = if turned > 0.0 { 1.0 } else { -1.0 };
            return self.change_font(self.settings.font_size + step);
        }
        let mut lines = 3u32;
        // SAFETY: a valid place for the result, which stays 3 when it fails.
        unsafe {
            let place = (&raw mut lines).cast();
            _ = SystemParametersInfoW(
                SPI_GETWHEELSCROLLLINES,
                0,
                Some(place),
                SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS(0),
            );
        }
        // More than anybody means is Windows' way to say a screen at a time.
        self.wheel -= turned / WHEEL_STEP * lines.min(20) as f32;
        let whole = self.wheel.trunc();
        if self.choices.is_some() {
            let step = self.wheel * self.px(12.0);
            self.wheel = 0.0;
            self.chosen_from.0 = (self.chosen_from.0 + step).clamp(0.0, self.chosen_from.1);
            return self.redraw();
        }
        if self.popup.is_none()
            && let Some(view) = self.view_at(at)
        {
            let step = self.wheel * self.px(18.0);
            self.wheel = 0.0;
            if let Some((scrolled, most)) = self.turned.get_mut(&view) {
                *scrolled = (*scrolled + step).clamp(0.0, *most);
            }
            return self.redraw();
        }
        let is_in_list = matches!(self.popup, Some(Popup::Plugins | Popup::Folders | Popup::Options));
        if is_in_list || self.popup.is_none() && self.layout.list.contains(at) {
            let step = self.wheel * self.px(12.0);
            self.wheel = 0.0;
            let (place, most) = if is_in_list {
                (&mut self.scrolled.1, self.can_scroll.1)
            } else {
                (&mut self.scrolled.0, self.can_scroll.0)
            };
            *place = (*place + step).clamp(0.0, most);
            return self.redraw();
        }
        self.wheel -= whole;
        if whole != 0.0
            && self.popup.is_none()
            && let Some(place) = self.place(at)
        {
            self.app.wheel(whole as isize, place, modifiers);
        }
    }

    /// The view that is scrolled there.
    fn view_at(&self, at: (f32, f32)) -> Option<String> {
        let layout = &self.layout;
        for (area, rect) in [
            (Area::Top, layout.top),
            (Area::Bottom, layout.bottom),
            (Area::Right, layout.right),
        ] {
            if rect.contains(at) {
                return views::shown_in(&self.state, &self.settings, area).map(|view| view.id.clone());
            }
        }
        self.center.clone().filter(|_| layout.terminal.contains(at))
    }

    // The keyboard

    /// True when the key was used, and must not become a character too.
    fn key(&mut self, key: VIRTUAL_KEY) -> bool {
        let modifiers = keys::modifiers();
        // An input method has it, or Windows: Alt+F4 and Alt+Space.
        if key == VK_PROCESSKEY || modifiers.alt && matches!(key, VK_F4 | VK_SPACE) {
            return false;
        }
        if self.popup.is_some() {
            match key {
                VK_ESCAPE => self.act(Action::ClosePopup),
                VK_RETURN => match self.popup.clone() {
                    Some(Popup::Ask { action, .. }) => self.act(action),
                    Some(Popup::Pair) => self.act(Action::ClosePopup),
                    _ => {}
                },
                _ => {}
            }
            return true;
        }
        if let Some(shortcut) = keys::shortcut(key, modifiers).filter(|_| !keys::is_alt_gr())
            && self.shortcut(shortcut)
        {
            return true;
        }
        // Nobody types in a terminal that is not seen.
        if self.center.is_some() {
            return true;
        }
        if let Some(key) = keys::special(key) {
            self.touch();
            self.app.key(key, modifiers);
            return true;
        }
        if (modifiers.control || modifiers.alt)
            && !keys::is_alt_gr()
            && let Some(character) = keys::character(key)
        {
            self.touch();
            self.app.text(character.encode_utf8(&mut [0; 4]), modifiers);
            return true;
        }
        false
    }

    /// False when it is the program's key after all.
    fn shortcut(&mut self, shortcut: Shortcut) -> bool {
        let sessions: Vec<SessionId> = self.state.sessions.iter().map(|session| session.id).collect();
        let open = self.state.opening.or(self.state.open);
        let place = sessions
            .iter()
            .position(|session| Some(*session) == open)
            .unwrap_or(0);
        let count = sessions.len();
        let show = |window: &mut Self, place: usize| {
            if let Some(session) = sessions.get(place) {
                window.act(Action::Open(*session));
            }
        };
        match shortcut {
            Shortcut::NewTerminal => self.act(Action::Start { launcher: None }),
            Shortcut::OpenFolder => self.act(Action::ChooseFolder),
            Shortcut::CloseTab => {
                if let Some(view) = self.center.clone() {
                    self.act(Action::HideView(view));
                } else if let Some(open) = open {
                    self.act(Action::AskEnd(open));
                }
            }
            Shortcut::NextTab => show(self, (place + 1) % count.max(1)),
            Shortcut::PreviousTab => show(self, (place + count.max(1) - 1) % count.max(1)),
            Shortcut::Tab(place) => show(self, place),
            Shortcut::Copy { or_types } => return self.copy() || !or_types,
            Shortcut::Paste => self.paste(),
            Shortcut::SelectAll => self.app.select_all(),
            Shortcut::Larger => self.change_font(self.settings.font_size + 1.0),
            Shortcut::Smaller => self.change_font(self.settings.font_size - 1.0),
            Shortcut::UsualSize => self.change_font(FONT_SIZE),
            Shortcut::List => self.act(Action::ToggleList),
            Shortcut::Options => self.act(Action::ShowOptions),
            Shortcut::FullScreen => {
                self.is_full_screen = !self.is_full_screen;
                self.after.push(After::FullScreen(self.is_full_screen));
            }
            Shortcut::PageUp | Shortcut::PageDown => {
                let page = self.screen.scroll.in_view.saturating_sub(1) as isize;
                let is_up = shortcut == Shortcut::PageUp;
                self.app.scroll(if is_up { -page } else { page });
            }
        }
        true
    }

    /// Characters, from the keyboard or from a program that types for one.
    fn typed(&mut self, unit: u16) {
        if self.popup.is_some() || self.center.is_some() {
            return;
        }
        let units = match (self.half.take(), unit) {
            (_, 0xD800..=0xDBFF) => {
                self.half = Some(unit);
                return;
            }
            (Some(half), 0xDC00..=0xDFFF) => vec![half, unit],
            // Keys that write no character were taken when they went down.
            (_, 0..=0x1F | 0x7F) => return,
            _ => vec![unit],
        };
        self.touch();
        self.app
            .text(&String::from_utf16_lossy(&units), Modifiers::default());
    }

    fn change_font(&mut self, size: f32) {
        self.settings.set_font_size(size);
        if let Some(renderer) = &self.renderer
            && let Ok(grid) = Grid::new(renderer, &self.settings.font, self.settings.font_size, self.scale)
        {
            self.grid = Some(grid);
        }
        self.arrange();
        self.redraw();
    }

    // An input method

    fn place_composition(&mut self) {
        let (Some(grid), Some(cursor)) = (&self.grid, self.screen.cursor) else {
            return;
        };
        let cell = grid.cursor_cell(self.origin(), cursor);
        let at = POINT {
            x: cell.x as i32,
            y: cell.y as i32,
        };
        // SAFETY: a context of this window, given back.
        unsafe {
            let context = ImmGetContext(self.handle);
            let composition = COMPOSITIONFORM {
                dwStyle: CFS_POINT,
                ptCurrentPos: at,
                ..Default::default()
            };
            _ = ImmSetCompositionWindow(context, &composition);
            // The list of candidates goes under the line, not over it.
            let candidates = CANDIDATEFORM {
                dwIndex: 0,
                dwStyle: CFS_EXCLUDE,
                ptCurrentPos: at,
                rcArea: RECT {
                    left: at.x,
                    top: at.y,
                    right: cell.right() as i32,
                    bottom: cell.bottom() as i32,
                },
            };
            _ = ImmSetCandidateWindow(context, &candidates);
            _ = ImmReleaseContext(self.handle, context);
        }
    }

    fn compose(&mut self, what: u32) {
        // SAFETY: a context of this window, given back.
        let read = |part: IME_COMPOSITION_STRING| unsafe {
            let context = ImmGetContext(self.handle);
            let size = ImmGetCompositionStringW(context, part, None, 0).max(0) as usize;
            let mut text = vec![0u16; size / 2];
            let place = text.as_mut_ptr().cast();
            ImmGetCompositionStringW(context, part, Some(place), size as u32);
            _ = ImmReleaseContext(self.handle, context);
            String::from_utf16_lossy(&text)
        };
        if what & GCS_RESULTSTR.0 != 0 {
            let text = read(GCS_RESULTSTR);
            self.composing.clear();
            if self.popup.is_none() && self.center.is_none() && !text.is_empty() {
                self.app.text(&text, Modifiers::default());
            }
        }
        if what & GCS_COMPSTR.0 != 0 {
            self.composing = read(GCS_COMPSTR);
        }
        self.place_composition();
        self.touch();
    }

    // The clipboard

    /// False when nothing is selected.
    fn copy(&mut self) -> bool {
        let Some(text) = self.app.selected_text().filter(|text| !text.is_empty()) else {
            return false;
        };
        // Another program may have the clipboard open: the selection stays, to try again.
        if clipboard::write(self.handle, &text).is_ok() {
            self.app.clear_selection();
        }
        true
    }

    fn paste(&mut self) {
        if let Some(text) = clipboard::read(self.handle) {
            self.touch();
            self.app.paste(&text);
        }
    }

    fn copy_or_paste(&mut self) {
        if !self.copy() {
            self.paste();
        }
    }

    /// The paths of files, in quotes where they need them.
    fn dropped(&mut self, files: HDROP) {
        // SAFETY: what the message gives, let go once.
        let paths = unsafe {
            let count = DragQueryFileW(files, u32::MAX, None);
            let read = |index| {
                let mut path = vec![0; DragQueryFileW(files, index, None) as usize + 1];
                let length = DragQueryFileW(files, index, Some(&mut path)) as usize;
                String::from_utf16_lossy(&path[..length])
            };
            let paths: Vec<String> = (0..count).map(read).collect();
            DragFinish(files);
            paths
        };
        if self.state.current.as_deref() != Some(App::HERE) {
            // They are of no use on another computer.
            return;
        }
        if let [file] = &paths[..]
            && file.to_ascii_lowercase().ends_with(".wasm")
        {
            return self.app.look_at_plugin(Some(file), None);
        }
        let quoted = |path: &String| {
            if path.contains(|c: char| c.is_whitespace() || "&'()".contains(c)) {
                format!("\"{path}\"")
            } else {
                path.clone()
            }
        };
        let text = paths.iter().map(quoted).collect::<Vec<_>>().join(" ");
        if self.popup.is_none() && self.center.is_none() {
            self.app.paste(&text);
        }
    }

    // What is clicked

    fn close_menu(&mut self) {
        if matches!(self.popup, Some(Popup::Menu { .. })) {
            self.popup = None;
            self.redraw();
        }
    }

    fn menu(&mut self, items: Vec<Item>) {
        // Below what was clicked.
        let at = self.pointer.unwrap_or_default();
        let hit = self.hit_at(at).map(|hit| hit.rect);
        let at = hit.map_or(at, |rect| (rect.x, rect.bottom()));
        self.popup = Some(Popup::Menu { at, items });
    }

    /// Below what was clicked, over the dialog that has it.
    fn choose_from(&mut self, items: Vec<Item>) {
        let at = self.pointer.unwrap_or_default();
        let hit = self.hit_at(at).map(|hit| hit.rect);
        self.choices = Some((hit.map_or(at, |rect| (rect.x, rect.bottom())), items));
        self.chosen_from = (0.0, 0.0);
    }

    fn act(&mut self, action: Action) {
        // What a menu offers closes it; a dialog stays until it is done.
        self.close_menu();
        if self.choices.take().is_some() && action == Action::ClosePopup {
            return self.redraw();
        }
        match action {
            Action::Nothing
            | Action::Terminal
            | Action::Scrollbar
            | Action::ListEdge
            | Action::RightEdge
            | Action::BottomEdge => {}
            Action::ToggleList => {
                self.settings.is_list_open = !self.settings.is_list_open;
                self.arrange();
            }
            Action::ShowSessions => {
                let has_view = self.settings.shown.remove(&Area::Left).is_some();
                self.settings.is_list_open = has_view || !self.settings.is_list_open;
                self.scrolled.0 = 0.0;
                self.arrange();
            }
            Action::TogglePanel => {
                self.settings.is_panel_open = !self.settings.is_panel_open;
                self.arrange();
            }
            Action::ShowComputers => self.menu(chrome::computer_items(&self.state)),
            Action::Open(session) => {
                if self.center.take().is_some() {
                    self.arrange();
                }
                if self.state.opening.or(self.state.open) != Some(session) {
                    self.app.open(session);
                }
                let found = self.state.sessions.iter().find(|known| known.id == session);
                if self.folder.is_none()
                    && let Some(session) = found
                {
                    self.folder = Some(session.cwd.clone());
                }
            }
            Action::ShowFolders => {
                let items = folders::items(&self.state, &self.settings, self.folder.as_deref());
                if let [only] = &items[..] {
                    return self.act(only.action.clone());
                }
                self.menu(items);
            }
            Action::ChooseFolder => {
                let computer = self.state.current.clone().unwrap_or_default();
                let last = self.settings.recent_on(&computer).first().cloned();
                let first = self.folder.clone().or(last);
                if computer == App::HERE {
                    self.after.push(After::ChooseFolder(first));
                } else {
                    self.scrolled.1 = 0.0;
                    self.popup = Some(Popup::Folders);
                    self.app.end_listing();
                    self.app.list_folders(None);
                }
            }
            Action::LookInto(folder) => {
                self.scrolled.1 = 0.0;
                self.app.list_folders(Some(&folder));
            }
            Action::ForgetFolder(folder) => {
                let computer = self.state.current.clone().unwrap_or_default();
                self.settings.forget_folder(&computer, &folder);
            }
            Action::OpenFolder(folder) => {
                self.popup = None;
                self.app.end_listing();
                let (folder, computer) = (
                    folders::written(&folder),
                    self.state.current.clone().unwrap_or_default(),
                );
                if computer == App::HERE && !Path::new(&folder).is_dir() {
                    self.settings.forget_folder(&computer, &folder);
                    self.wanted = None;
                    self.app.say(&words::no_folder(&folder));
                } else {
                    self.settings.opened_folder(&computer, &folder);
                    self.folder = Some(folder);
                    self.remember();
                    if self.center.take().is_some() {
                        self.arrange();
                    }
                    let wanted = self.wanted.take().unwrap_or(Wanted::InFolder);
                    self.start(wanted);
                }
            }
            Action::AskEnd(id) => {
                let found = self.state.sessions.iter().find(|session| session.id == id);
                // A shell is closed as any tab is; an agent may be at work.
                match found {
                    Some(session) if session.look().is_some_and(|look| look.is_careful) => {
                        self.popup = Some(Popup::Ask {
                            title: words::end_question(&session.title),
                            text: words::END_WARNING.into(),
                            yes: words::END.into(),
                            action: Action::End(id),
                        });
                    }
                    _ => self.app.end(id),
                }
            }
            Action::End(session) => {
                self.popup = None;
                self.app.end(session);
            }
            Action::ShowStartMenu => self.menu(chrome::start_items(&self.state)),
            Action::Start { launcher } => {
                if self.center.take().is_some() {
                    self.arrange();
                }
                self.start(Wanted::New(launcher));
            }
            Action::Connect(computer) => {
                if self.state.current.as_deref() != Some(&computer) {
                    self.app.connect(&computer);
                }
            }
            Action::AskForget(id) => {
                if let Some(computer) = self.state.computers.iter().find(|computer| computer.id == id) {
                    self.popup = Some(Popup::Ask {
                        title: words::forget_question(&computer.name),
                        text: words::forget_warning(&computer.name),
                        yes: words::FORGET.into(),
                        action: Action::Forget(id),
                    });
                }
            }
            Action::Forget(computer) => {
                self.popup = None;
                let was_current = self.state.current.as_deref() == Some(&computer);
                self.app.forget(&computer);
                if was_current {
                    self.act(Action::Connect(App::HERE.into()));
                }
            }
            Action::AddComputer => {
                self.adds += 1;
                let copied = clipboard::read(self.handle).unwrap_or_default();
                let link = Some(copied.trim()).filter(|text| PairingLink::parse(text).is_some());
                self.popup = Some(Popup::AddComputer {
                    link: link.unwrap_or_default().into(),
                    time: self.adds,
                });
            }
            Action::PairWithIt => {
                let (view, id) = chrome::LINK;
                self.app.pair(&fields::written(view, id).unwrap_or_default());
            }
            Action::PairDevice => {
                self.is_copied = false;
                self.popup = Some(Popup::Pair);
                self.app.start_pairing();
                // SAFETY: a timer of this window, for the time that is left.
                unsafe { SetTimer(Some(self.handle), COUNTDOWN, 1000, None) };
            }
            Action::CopyLink => {
                if let Some(pairing) = &self.state.pairing {
                    let link = pairing.link.to_url(CHANNEL);
                    self.is_copied = clipboard::write(self.handle, &link).is_ok();
                }
            }
            Action::RemoveDevice(device) => self.app.remove_device(&device),
            Action::TakeControl => self.app.take_control(),
            Action::DismissMessage => self.app.dismiss_message(),
            Action::ShowView(view) => self.show_view(&view),
            Action::HideView(view) => self.hide_view(&view),
            Action::ShowViewMenu(view) => self.menu(self.places_for(&view)),
            Action::MoveView(view, area) => {
                // The panel stays for the others that are in it.
                let is_panel_open = self.settings.is_panel_open;
                self.hide_view(&view);
                self.settings.is_panel_open = is_panel_open;
                self.settings.places.insert(view.clone(), area);
                self.show_view(&view);
            }
            Action::InView { view, action, is_on } => {
                self.popup = None;
                self.app.act(&view, &action, is_on, fields::written_in(&view));
            }
            Action::Ask { title, yes, action } => {
                let is_removal = matches!(*action, Action::RemovePlugin(_));
                self.popup = Some(Popup::Ask {
                    title,
                    text: if is_removal {
                        words::REMOVE_PLUGIN_WARNING.into()
                    } else {
                        String::new()
                    },
                    yes,
                    action: *action,
                });
            }
            Action::Answer { notice, action } => {
                self.app.answer(&notice, Some(&action), None);
            }
            Action::HideNotice(notice) => {
                let notices = &self.state.notices;
                self.hidden
                    .retain(|id| notices.iter().any(|known| known.id == *id));
                self.hidden.insert(notice);
            }
            Action::ShowOptions => {
                self.scrolled.1 = 0.0;
                self.popup = Some(Popup::Options);
            }
            Action::ChangeHost(change) => self.app.change_settings(change),
            Action::SaveStartup => {
                let (view, id) = options::STARTUP;
                self.app.change_settings(SettingsChange {
                    startup: fields::written(view, id),
                    ..Default::default()
                });
            }
            Action::ShowShells => self.choose_from(options::shells(&self.state)),
            Action::ShowFonts => {
                let there = self.renderer.as_ref().map(|renderer| monospaced(&renderer.write));
                match there {
                    Some(Ok(fonts)) => self.choose_from(options::fonts(&fonts, &self.settings.font)),
                    Some(Err(error)) => self.app.say(&error.message()),
                    None => {}
                }
            }
            Action::SetFont(font) => {
                self.settings.font = font;
                self.change_font(self.settings.font_size);
            }
            Action::FontBy(step) => self.change_font(self.settings.font_size + step as f32),
            Action::SetCursor(shape) => {
                self.settings.cursor = shape;
                self.app.set_cursor(shape.style());
            }
            Action::SetBlinks(blinks) => {
                self.settings.blinks = blinks;
                self.touch();
            }
            Action::SetFlashes(flashes) => self.settings.flashes = flashes,
            Action::SetAutostart(is_on) => {
                if let Err(error) = autostart::set(is_on) {
                    self.app.say(&error.to_string());
                }
            }
            Action::OpenLink(link) => self.browse(link),
            Action::ShowPlugins => {
                self.scrolled.1 = 0.0;
                self.popup = Some(Popup::Plugins);
                self.app.visit_market();
            }
            Action::SwitchPlugin(id, is_on) => self.app.switch_plugin(&id, is_on),
            Action::RemovePlugin(id) => {
                self.app.remove_plugin(&id);
                self.act(Action::ShowPlugins);
            }
            Action::LookAtPlugin(id) => self.app.look_at_plugin(None, Some(&id)),
            Action::ChoosePluginFile => self.after.push(After::ChoosePluginFile),
            Action::TakeOffer => {
                self.app.take_offer(true);
                self.act(Action::ShowPlugins);
            }
            Action::ClosePopup => match self.popup.take() {
                Some(Popup::Offer) => {
                    self.app.take_offer(false);
                    self.act(Action::ShowPlugins);
                }
                Some(Popup::Pair) => self.app.end_pairing(),
                Some(Popup::Options) => self.remember(),
                Some(Popup::Folders) => {
                    self.wanted = None;
                    self.app.end_listing();
                }
                Some(Popup::AddComputer { .. }) => self.app.cancel_pair(),
                _ => {}
            },
            Action::Minimize => self.after.push(After::Show(SW_MINIMIZE)),
            Action::Maximize => {
                // SAFETY: a plain call.
                let is_maximized = unsafe { IsZoomed(self.handle).as_bool() };
                let how = if is_maximized { SW_RESTORE } else { SW_MAXIMIZE };
                self.after.push(After::Show(how));
            }
            Action::CloseWindow => self.after.push(After::Close),
        }
        self.redraw();
    }

    /// Where a view can go.
    fn places_for(&self, id: &str) -> Vec<Item> {
        let now = self.view(id).map(|view| views::area_of(view, &self.settings));
        let item = |label: &str, action| Item {
            icon: icons::named("open"),
            color: theme::DIM,
            label: label.into(),
            keys: "",
            action,
            is_apart: false,
        };
        let places = [
            (Area::Left, words::MOVE_LEFT),
            (Area::Right, words::MOVE_RIGHT),
            (Area::Top, words::MOVE_TOP),
            (Area::Bottom, words::MOVE_BOTTOM),
            (Area::Center, words::MOVE_CENTER),
        ];
        let others = places.into_iter().filter(|(area, _)| now != Some(*area));
        let mut items: Vec<_> = others
            .map(|(area, label)| item(label, Action::MoveView(id.into(), area)))
            .collect();
        items.push(Item {
            icon: icons::CLOSE,
            ..item(words::HIDE, Action::HideView(id.into()))
        });
        items
    }

    fn remember(&mut self) {
        let mut placement = WINDOWPLACEMENT {
            length: size_of::<WINDOWPLACEMENT>() as u32,
            ..Default::default()
        };
        // SAFETY: a valid place for the result.
        if !self.is_full_screen && unsafe { GetWindowPlacement(self.handle, &mut placement) }.is_ok() {
            let rect = placement.rcNormalPosition;
            self.settings.place = Some([rect.left, rect.top, rect.right, rect.bottom]);
            // SAFETY: a plain call.
            self.settings.is_maximized = unsafe { IsZoomed(self.handle).as_bool() };
        }
        if let Err(error) = self.settings.save() {
            eprintln!("AgentTerm: the window's settings could not be saved: {error}");
        }
    }
}

fn is_window_button(part: WPARAM) -> bool {
    matches!(part.0 as u32, HTMINBUTTON | HTMAXBUTTON | HTCLOSE)
}

fn button_of(message: u32) -> Button {
    match message {
        WM_LBUTTONDOWN | WM_LBUTTONUP => Button::Left,
        WM_RBUTTONDOWN | WM_RBUTTONUP => Button::Right,
        _ => Button::Middle,
    }
}
