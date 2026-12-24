//! Keeps the connection to the computer in use: a thread that connects, listens, and tries again.

use super::*;

/// On a connection of its own: the computer in use stays until the other one is paired.
pub fn pair(app: &App, link: PairingLink) {
    let mut number = 0;
    app.update(|inner| {
        inner.stop_adding();
        inner.state.adding = Some(Adding::default());
        number = inner.adding;
    });
    let app = app.clone();
    thread::spawn(move || {
        let name = &link.name;
        let failed = |problem: String| {
            app.update(|inner| {
                if inner.adding == number {
                    inner.adding_with = None;
                    inner.state.adding = Some(Adding {
                        problem: Some(problem),
                    });
                }
            });
        };
        let credential = Credential::Code(link.code.clone());
        let (connection, events) = match Connection::open(&link.url, credential, app.identity()) {
            Ok(opened) => opened,
            Err(error) => {
                return failed(format!(
                    "{name} cannot be reached: {error}. Check that both computers are on the same Tailscale \
                     network, then try again."
                ));
            }
        };
        {
            let mut inner = app.lock();
            if inner.adding != number {
                return;
            }
            inner.adding_with = Some(connection);
        }
        for event in events {
            match event {
                Event::Message(HostMessage::Core(ServerMessage::Paired { device, token })) => {
                    let paired = Computer {
                        id: device,
                        name: link.name.clone(),
                        url: link.url.clone(),
                        token,
                        is_here: false,
                    };
                    return added(&app, number, paired);
                }
                Event::Message(HostMessage::Core(ServerMessage::Error { text, .. })) => {
                    return failed(match text.as_str() {
                        "invalid pairing code" => {
                            "That link has expired or was already used. Make another code on the other \
                             computer, and try again."
                                .into()
                        }
                        _ => text,
                    });
                }
                Event::Closed => break,
                _ => {}
            }
        }
        failed(format!("{name} ended the connection. Try again."));
    });
}

/// Goes over to it, unless that was given up while the last word was on its way.
fn added(app: &App, number: u64, computer: Computer) {
    let mut is_wanted = false;
    app.update(|inner| {
        is_wanted = inner.adding == number;
        let kept = inner.computers.add(computer.clone());
        inner.state.computers = inner.computers.list().to_vec();
        if let Err(error) = kept {
            is_wanted = false;
            let name = &computer.name;
            inner.state.message = Some(format!(
                "{name} is paired, but only until this is closed: it could not be kept: {error}"
            ));
            inner.stop_adding();
        }
    });
    if is_wanted {
        connect(app, computer);
    }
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
                for half in &mut inner.halves {
                    half.wants_size |= std::mem::take(&mut half.on_screen.is_ours);
                    half.on_screen.used_by = None;
                }
                inner.state.status = Status::Connecting;
            });
            false
        }
    }
}
