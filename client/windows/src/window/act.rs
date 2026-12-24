//! What is clicked, or asked for with a key.

use std::process::Command;

use agentterm_desktop::{Beginning, Next};
use agentterm_model::{App, Side};
use agentterm_protocol::{PairingLink, SessionId, SettingsChange, ui::Area};
use windows::{
    Win32::UI::{
        Shell::ShellExecuteW,
        WindowsAndMessaging::{IsZoomed, SW_MAXIMIZE, SW_MINIMIZE, SW_RESTORE, SW_SHOWNORMAL, SetTimer},
    },
    core::{HSTRING, w},
};

use super::{After, BEGINNING, COUNTDOWN, Window};
use crate::{
    autostart,
    chrome::{self, Action, Item, Popup, icons},
    clipboard,
    draw::monospaced,
    fields,
    host::{self, CHANNEL},
    options, words,
};

impl Window {
    pub(super) fn act(&mut self, action: Action) {
        // What a menu offers closes it; a dialog stays until it is done.
        self.close_menu();
        if self.choices.take().is_some() && action == Action::ClosePopup {
            return self.redraw();
        }
        match action {
            Action::Nothing
            | Action::Terminal(_)
            | Action::Scrollbar(_)
            | Action::SplitEdge
            | Action::ListEdge
            | Action::RightEdge
            | Action::BottomEdge => {}

            // Sessions
            Action::Open(session) => self.open(session),
            Action::ShowStartMenu => {
                let items = chrome::start_items(&self.desk);
                if let [only] = &items[..] {
                    return self.act(only.action.clone());
                }
                self.menu(items);
            }
            Action::NewWindow => self.open_another(None),
            Action::SplitBy(axis) => {
                let next = self.desk.split_by(axis);
                self.go_on(next);
            }
            Action::OtherHalf => self.turn_to(self.desk.side().other()),
            Action::Start(program) => {
                let next = self.desk.start(program);
                self.go_on(next);
            }
            Action::AskEnd(id) => match self.desk.careful(id) {
                Some(session) => {
                    let title = words::end_question(&session.title);
                    self.ask(title, words::END_WARNING, words::END, Action::End(id));
                }
                None => self.app.end(id),
            },
            Action::End(session) => {
                self.popup = None;
                self.app.end(session);
            }
            Action::TakeControl => self.app.take_control(),

            // Folders
            Action::ChooseFolder => self.choose_folder(),
            Action::LookInto(folder) => {
                self.scrolled.1 = 0.0;
                self.app.list_folders(Some(&folder));
            }
            Action::OpenFolder(folder) => self.open_folder(&folder),
            Action::ForgetFolder(folder) => self.desk.forget_folder(&folder),

            // Computers and devices
            Action::ShowComputers => self.menu(chrome::computer_items(&self.desk)),
            Action::Connect(computer) => {
                if self.desk.computer_id() != computer {
                    self.app.connect(&computer);
                }
            }
            Action::AskForget(id) => self.ask_forget(id),
            Action::Forget(computer) => {
                self.popup = None;
                let was_current = self.desk.computer_id() == computer;
                self.app.forget(&computer);
                if was_current {
                    self.app.connect(App::HERE);
                }
            }
            Action::AddComputer => self.add_computer(),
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
                if let Some(pairing) = &self.desk.state.pairing {
                    let link = pairing.link.to_url(CHANNEL);
                    self.is_copied = clipboard::write(self.handle, &link).is_ok();
                }
            }
            Action::RemoveDevice(device) => self.app.remove_device(&device),

            // Views
            Action::ToggleList => {
                self.desk.settings.is_list_open ^= true;
                self.arrange();
            }
            Action::TogglePanel => {
                self.desk.settings.is_panel_open ^= true;
                self.arrange();
            }
            Action::ShowSessions => {
                self.desk.show_sessions();
                self.arrange();
            }
            Action::ShowView(view) => {
                self.desk.show_view(&view);
                self.arrange();
            }
            Action::HideView(view) => {
                self.desk.hide_view(&view);
                self.arrange();
            }
            Action::ShowViewMenu(view) => self.menu(self.places_for(&view)),
            Action::MoveView(view, area) => {
                self.desk.move_view(&view, area);
                self.arrange();
            }
            Action::InView { view, action, is_on } => {
                self.popup = None;
                self.app.act(&view, &action, is_on, fields::written_in(&view));
            }

            // What the user is told and asked
            Action::Ask { title, yes, action } => {
                let is_removal = matches!(*action, Action::RemovePlugin(_));
                let text = if is_removal {
                    words::REMOVE_PLUGIN_WARNING
                } else {
                    ""
                };
                self.ask(title, text, &yes, *action);
            }
            Action::Answer { notice, action } => {
                self.app.answer(&notice, Some(&action), None);
            }
            Action::HideNotice(notice) => self.desk.hide_notice(&notice),
            Action::DismissMessage => self.app.dismiss_message(),

            // Settings
            Action::ShowOptions => self.show_list(Popup::Options),
            Action::ChangeHost(change) => self.app.change_settings(change),
            Action::ShowShells => self.choose_from(options::shells(&self.desk.state)),
            Action::ShowFonts => self.show_fonts(),
            Action::SetFont(font) => {
                self.desk.settings.font = font;
                self.change_font(self.desk.settings.font_size);
            }
            Action::FontBy(step) => self.change_font(self.desk.settings.font_size + step as f32),
            Action::SetCursor(shape) => {
                self.desk.settings.cursor = shape;
                self.app.set_cursor(shape.style());
            }
            Action::SetBlinks(blinks) => {
                self.desk.settings.blinks = blinks;
                self.touch();
            }
            Action::SetFlashes(flashes) => self.desk.settings.notifies = flashes,
            Action::SetAutostart(is_on) => {
                if let Err(error) = autostart::set(is_on) {
                    self.app.say(&error.to_string());
                }
            }
            Action::AskRestart => {
                self.close_popup();
                let title = words::RESTART_QUESTION.into();
                self.ask(title, words::RESTART_WARNING, words::RESTART, Action::Restart);
            }
            Action::Restart => {
                self.popup = None;
                host::restart(&self.app);
            }
            Action::OpenLink(link) => self.browse(link),

            // Plugins
            Action::ShowPlugins => {
                self.show_list(Popup::Plugins);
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

            // The window
            Action::ClosePopup => self.close_popup(),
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

    // Sessions and folders

    /// Does what follows from what was decided.
    pub(super) fn go_on(&mut self, next: Option<Next>) {
        // First, so that what starts in a new half has its size at once.
        self.arrange();
        match next.and_then(|next| next.go_on(&self.app)) {
            Some(Next::ChooseFolder) => self.choose_folder(),
            Some(Next::OpenWindow(beginning)) => self.open_another(Some(&beginning)),
            _ => {}
        }
    }

    /// The keys go to that half from here on.
    pub(super) fn turn_to(&mut self, side: Side) {
        if side != self.desk.side() {
            self.desk.turn_to(side);
            self.composing.clear();
            self.desk.tell(&self.app);
            self.touch();
        }
    }

    fn open(&mut self, session: SessionId) {
        let next = self.desk.open(session);
        self.go_on(next);
    }

    fn choose_folder(&mut self) {
        if self.desk.is_on_this_computer() {
            let first = self.desk.first_folder().map(str::to_owned);
            self.after.push(After::ChooseFolder(first));
        } else {
            self.show_list(Popup::Folders);
            self.app.end_listing();
            self.app.list_folders(None);
        }
    }

    fn open_folder(&mut self, folder: &str) {
        self.popup = None;
        self.app.end_listing();
        match self.desk.open_folder(folder) {
            Ok(next) => {
                self.remember();
                self.go_on(next);
            }
            Err(why) => self.app.say(&why),
        }
    }

    // Menus and dialogs

    pub(super) fn close_menu(&mut self) {
        if matches!(self.popup, Some(Popup::Menu { .. })) {
            self.popup = None;
            self.redraw();
        }
    }

    /// The place below what was clicked.
    fn below_pointer(&self) -> (f32, f32) {
        let at = self.pointer.unwrap_or_default();
        self.hit_at(at).map_or(at, |hit| (hit.rect.x, hit.rect.bottom()))
    }

    /// Each window is a program of its own: one that fails takes no other with it.
    fn open_another(&mut self, beginning: Option<&Beginning>) {
        // It begins as this one is now.
        self.remember();
        let started = std::env::current_exe().and_then(|program| {
            let mut another = Command::new(program);
            if let Some(Beginning { computer, folder }) = beginning {
                another.args([BEGINNING, computer, folder]);
            }
            another.spawn()
        });
        if let Err(error) = started {
            self.app.say(&words::no_window(&error));
        }
    }

    fn menu(&mut self, items: Vec<Item>) {
        let at = self.below_pointer();
        self.popup = Some(Popup::Menu { at, items });
    }

    /// Over the dialog that has what was clicked.
    fn choose_from(&mut self, items: Vec<Item>) {
        self.choices = Some((self.below_pointer(), items));
        self.chosen_from = (0.0, 0.0);
    }

    fn show_fonts(&mut self) {
        let there = self.renderer.as_ref().map(|renderer| monospaced(&renderer.write));
        match there {
            Some(Ok(fonts)) => self.choose_from(options::fonts(&fonts, &self.desk.settings.font)),
            Some(Err(error)) => self.app.say(&error.message()),
            None => {}
        }
    }

    /// A dialog with a list in it, from its top.
    fn show_list(&mut self, popup: Popup) {
        self.scrolled.1 = 0.0;
        self.popup = Some(popup);
    }

    fn ask(&mut self, title: String, text: &str, yes: &str, action: Action) {
        self.popup = Some(Popup::Ask {
            title,
            text: text.into(),
            yes: yes.into(),
            action,
        });
    }

    fn ask_forget(&mut self, id: String) {
        let mut computers = self.desk.state.computers.iter();
        if let Some(computer) = computers.find(|computer| computer.id == id) {
            let title = words::forget_question(&computer.name);
            let text = words::forget_warning(&computer.name);
            self.ask(title, &text, words::FORGET, Action::Forget(id));
        }
    }

    /// With the link that was copied, if one was.
    fn add_computer(&mut self) {
        self.adds += 1;
        let copied = clipboard::read(self.handle).unwrap_or_default();
        let link = Some(copied.trim()).filter(|text| PairingLink::parse(text).is_some());
        self.popup = Some(Popup::AddComputer {
            link: link.unwrap_or_default().into(),
            time: self.adds,
        });
    }

    fn close_popup(&mut self) {
        match self.popup.take() {
            Some(Popup::Offer) => {
                self.app.take_offer(false);
                self.act(Action::ShowPlugins);
            }
            Some(Popup::Pair) => self.app.end_pairing(),
            Some(Popup::Options) => {
                self.save_startup();
                self.remember();
            }
            Some(Popup::Folders) => {
                self.desk.choose_none();
                self.app.end_listing();
            }
            Some(Popup::AddComputer { .. }) => self.app.cancel_pair(),
            _ => {}
        }
    }

    /// What is written in the settings' field.
    fn save_startup(&self) {
        let (view, id) = options::STARTUP;
        let saved = self.desk.state.settings.as_ref().map(|host| &host.startup);
        let written = fields::written(view, id);
        if written.is_some() && saved.is_some() && written.as_ref() != saved {
            self.app.change_settings(SettingsChange {
                startup: written,
                ..Default::default()
            });
        }
    }

    /// Where a view can go.
    fn places_for(&self, id: &str) -> Vec<Item> {
        let now = self.desk.view(id).map(|view| self.desk.settings.area(view));
        let places = [
            (Area::Left, words::MOVE_LEFT),
            (Area::Right, words::MOVE_RIGHT),
            (Area::Top, words::MOVE_TOP),
            (Area::Bottom, words::MOVE_BOTTOM),
            (Area::Center, words::MOVE_CENTER),
        ];
        let others = places.into_iter().filter(|(area, _)| now != Some(*area));
        let moves = others
            .map(|(area, label)| Item::new(icons::named("open"), label, Action::MoveView(id.into(), area)));
        let hide = Item::new(icons::CLOSE, words::HIDE, Action::HideView(id.into()));
        moves.chain([hide]).collect()
    }

    /// `link` is of the web: anything else Windows would run.
    pub(super) fn browse(&self, link: &str) {
        let (verb, wide) = (w!("open"), HSTRING::from(link));
        // SAFETY: a plain call; Windows opens the user's browser.
        let done = unsafe { ShellExecuteW(Some(self.handle), verb, &wide, None, None, SW_SHOWNORMAL) };
        // As it says a failure, for want of anything better.
        if done.0 as usize <= 32 {
            self.app.say(&words::no_browser(link));
        }
    }
}
