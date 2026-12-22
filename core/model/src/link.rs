//! Keeps the connection to the computer in use: a thread that connects, listens, and tries again.

use super::*;

pub fn pair(app: &App, link: PairingLink) {
    let attempt = begin(app, None);
    let app = app.clone();
    thread::spawn(move || {
        let credential = Credential::Code(link.code.clone());
        let (connection, events) = match Connection::open(&link.url, credential, app.identity()) {
            Ok(opened) => opened,
            Err(error) => return fail(&app, attempt, format!("{} cannot be reached: {error}", link.name)),
        };
        if !keep(&app, attempt, connection) {
            return;
        }
        let mut computer = None;
        for event in events {
            if let Event::Message(HostMessage::Core(ServerMessage::Paired { device, token })) = &event {
                let (name, url) = (link.name.clone(), link.url.clone());
                let paired = Computer {
                    id: device.clone(),
                    name,
                    url,
                    token: token.clone(),
                    is_here: false,
                };
                computer = Some(paired.clone());
                app.update(|inner| {
                    inner.state.current = Some(paired.id.clone());
                    inner.state.message = inner.computers.add(paired).err().map(|error| error.to_string());
                    inner.state.computers = inner.computers.list().to_vec();
                });
                continue;
            }
            if !take(&app, attempt, event) {
                break;
            }
        }
        match computer {
            Some(computer) if is_current(&app, attempt) => stay(&app, attempt, &computer),
            Some(_) => {}
            None => fail(&app, attempt, String::new()),
        }
    });
}

pub fn connect(app: &App, computer: Computer) {
    let attempt = begin(app, Some(computer.id.clone()));
    let app = app.clone();
    thread::spawn(move || stay(&app, attempt, &computer));
}

fn begin(app: &App, current: Option<String>) -> u64 {
    let mut attempt = 0;
    app.update(|inner| {
        inner.leave();
        inner.state.current = current;
        inner.state.status = Status::Connecting;
        attempt = inner.attempt;
    });
    attempt
}

fn is_current(app: &App, attempt: u64) -> bool {
    app.lock().attempt == attempt
}

/// Connects again whenever the connection is lost, until another computer is chosen.
fn stay(app: &App, attempt: u64, computer: &Computer) {
    let mut failures = 0;
    while is_current(app, attempt) {
        let access = match &app.0.here {
            Some(here) if computer.is_here => here(),
            _ => Ok((computer.url.clone(), computer.token.clone())),
        };
        let opened =
            access.and_then(|(url, token)| Connection::open(&url, Credential::Token(token), app.identity()));
        match opened {
            Ok((connection, events)) => {
                if !keep(app, attempt, connection) {
                    return;
                }
                for event in events {
                    if let Event::Message(HostMessage::Core(ServerMessage::Error { text, .. })) = &event
                        && text == "invalid token"
                        && !computer.is_here
                    {
                        let name = &computer.name;
                        return fail(
                            app,
                            attempt,
                            format!("{name} no longer knows this device. Pair it again."),
                        );
                    }
                    if matches!(
                        event,
                        Event::Message(HostMessage::Core(ServerMessage::Welcome { .. }))
                    ) {
                        failures = 0;
                    }
                    if !take(app, attempt, event) {
                        break;
                    }
                }
            }
            Err(error) => {
                let text = format!("{} cannot be reached: {error}", computer.name);
                change(app, attempt, |inner| inner.state.message = Some(text));
            }
        }
        let pause = RETRY[failures.min(RETRY.len() - 1)];
        failures += 1;
        thread::sleep(pause);
    }
}

fn change(app: &App, attempt: u64, change: impl FnOnce(&mut Inner)) -> bool {
    {
        let mut inner = app.lock();
        if inner.attempt != attempt {
            return false;
        }
        change(&mut inner);
        inner.follow_views();
    }
    (app.0.changed)(Change::State);
    true
}

fn keep(app: &App, attempt: u64, connection: Connection) -> bool {
    change(app, attempt, |inner| inner.connection = Some(connection))
}

/// What was said before it, "invalid pairing code", explains more than an empty `reason`.
fn fail(app: &App, attempt: u64, reason: String) {
    change(app, attempt, |inner| {
        let said = inner.state.message.take();
        inner.leave();
        inner.state.message = if reason.is_empty() { said } else { Some(reason) };
    });
}

/// False when the connection is over, or is not wanted any more.
fn take(app: &App, attempt: u64, event: Event) -> bool {
    match event {
        Event::Message(message) => {
            let is_seen = matches!(
                message,
                HostMessage::Core(
                    ServerMessage::Attached { .. }
                        | ServerMessage::Resized { .. }
                        | ServerMessage::Replayed { .. }
                )
            );
            let is_wanted = change(app, attempt, |inner| inner.received(message));
            if is_wanted && is_seen {
                // The program may write nothing at its new size.
                (app.0.changed)(Change::Screen);
            }
            is_wanted
        }
        Event::Output { session, bytes } => {
            {
                let mut inner = app.lock();
                if inner.attempt != attempt {
                    return false;
                }
                inner.output(session, &bytes);
            }
            (app.0.changed)(Change::Screen);
            true
        }
        Event::Closed => {
            change(app, attempt, |inner| {
                inner.connection = None;
                // Not lost for good: asked for again with the session, when nobody else took it.
                inner.wants_size |= inner.state.is_ours;
                inner.state.is_ours = false;
                inner.state.used_by = None;
                inner.state.status = Status::Connecting;
            });
            false
        }
    }
}
