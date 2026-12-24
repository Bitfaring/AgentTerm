//! The program: its windows, links that open one, and what the desktop is told.

use std::env;

use agentterm_client::local;
use agentterm_desktop::Beginning;
use gtk::{gdk, gio, glib, prelude::*};

use crate::{autostart, host, theme, window::Window};

/// Of what a notification does when it is clicked: shows the session it names.
pub const SHOW: &str = "show";

pub fn run() -> glib::ExitCode {
    if env::args().any(|arg| arg == autostart::ONLY_HOST) {
        // Nobody looks yet; what the host itself says is in its log.
        if let Err(error) = host::reach() {
            eprintln!("AgentTerm: {error}");
        }
        return glib::ExitCode::SUCCESS;
    }
    glib::set_application_name(host::CHANNEL.app_name());
    glib::set_prgname(Some(host::ID));
    let mut flags = gio::ApplicationFlags::HANDLES_COMMAND_LINE;
    if env::var_os("AGENTTERM_STATE_DIR").is_some() {
        // A trial is apart from the app that is in use.
        flags |= gio::ApplicationFlags::NON_UNIQUE;
    }
    let app = gtk::Application::builder()
        .application_id(host::ID)
        .flags(flags)
        .build();
    app.connect_startup(|_| use_style());
    app.connect_command_line(|app, line| {
        let Some(window) = in_use(app) else {
            return glib::ExitCode::FAILURE;
        };
        window.win().present();
        let arguments = line.arguments();
        if let Some(link) = arguments.get(1).and_then(|link| link.to_str()) {
            window.add_computer_from(link);
        }
        glib::ExitCode::SUCCESS
    });
    // From the desktop, which starts the program for it when it has to.
    app.connect_activate(|app| {
        if let Some(window) = in_use(app) {
            window.win().present();
        }
    });
    let show = gio::SimpleAction::new(SHOW, Some(glib::VariantTy::STRING));
    let of = app.downgrade();
    show.connect_activate(move |_, session| {
        let session = session.and_then(|session| session.get::<String>());
        let session = session.and_then(|session| session.parse().ok());
        let has_tab = |one: &Window| one.with(|data| data.desk.tabs().any(|tab| Some(tab.id) == session));
        let its_own = Window::all().into_iter().rev().find(has_tab);
        let Some(window) = its_own.or_else(|| in_use(&of.upgrade()?)) else {
            return;
        };
        window.win().present();
        if let Some(session) = session {
            window.open_if_there(session);
        }
    });
    app.add_action(&show);
    app.run()
}

/// The window that was used last, made when there is none.
fn in_use(app: &gtk::Application) -> Option<Window> {
    Window::all().pop().or_else(|| open(app, None))
}

/// One more, for a folder when it is known.
pub fn open(app: &gtk::Application, beginning: Option<Beginning>) -> Option<Window> {
    let folder = match local::folder(host::CHANNEL) {
        Ok(folder) => folder,
        Err(error) => {
            eprintln!("AgentTerm: there is no folder for its files: {error}");
            return None;
        }
    };
    let window = Window::open_in(&folder, beginning);
    window.win().set_application(Some(app));
    Some(window)
}

pub fn use_style() {
    let Some(display) = gdk::Display::default() else {
        return;
    };
    // GTK's own controls are to be dark too.
    if let Some(settings) = gtk::Settings::default() {
        settings.set_gtk_application_prefer_dark_theme(true);
    }
    let style = gtk::CssProvider::new();
    style.load_from_string(theme::STYLE);
    gtk::style_context_add_provider_for_display(&display, &style, gtk::STYLE_PROVIDER_PRIORITY_APPLICATION);
}
