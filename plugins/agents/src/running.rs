//! An agent in a session: what it is doing, and what it waits to hear from the user.

use agentterm_host::ClientId;

use crate::{
    Event,
    state::{State, Typed},
};

/// A question, and the hook that waits to bring the answer.
struct Ask {
    hook: ClientId,
    state: State,
    subject: String,
}

/// Several tools may ask at once. The agent shows one question after the other.
#[derive(Default)]
pub struct Running {
    asks: Vec<Ask>,
    otherwise: Option<State>,
}

impl Running {
    pub fn state(&self) -> Option<&State> {
        self.asks
            .first()
            .map(|ask| &ask.state)
            .or(self.otherwise.as_ref())
    }

    /// Takes what a hook says. Those returned wait for an answer that was given elsewhere.
    pub fn hear(&mut self, hook: ClientId, event: Event) -> Vec<ClientId> {
        match event {
            Event::Asks { mut state, subject } => {
                // An answer names its question by the time.
                while self.asks.iter().any(|ask| ask.state.is_since(state.since())) {
                    state.later();
                }
                self.asks.push(Ask { hook, state, subject });
                Vec::new()
            }
            Event::Works { after: Some(subject) } => {
                self.work();
                let answered = self.asks.iter().position(|ask| ask.subject == subject);
                answered
                    .map(|index| self.asks.remove(index).hook)
                    .into_iter()
                    .collect()
            }
            Event::Works { after: None } => self.become_one(Some(State::working())),
            Event::Is(state) => self.become_one(Some(state)),
            Event::Idles if matches!(self.state(), Some(State::Done { .. }) | None) => Vec::new(),
            Event::Idles => self.become_one(Some(State::done(None))),
            Event::Ends => self.become_one(None),
        }
    }

    /// Someone typed in the session itself.
    pub fn typed(&mut self, bytes: &[u8]) -> Vec<ClientId> {
        let is_working = matches!(self.otherwise, Some(State::Working { .. }));
        match Typed::read(bytes) {
            // Its turn may be over, and then it says nothing more.
            Typed::Stop if is_working || !self.asks.is_empty() => self.become_one(None),
            Typed::Answer if !self.asks.is_empty() => {
                self.work();
                vec![self.asks.remove(0).hook]
            }
            _ => Vec::new(),
        }
    }

    /// Ends the wait for the question of that time, and says who brings the answer.
    pub fn take_ask(&mut self, since: f64) -> Option<ClientId> {
        let index = self.asks.iter().position(|ask| ask.state.is_since(since))?;
        self.work();
        Some(self.asks.remove(index).hook)
    }

    /// Whether its turn ended then, and nothing happened since.
    pub fn is_done_since(&self, since: f64) -> bool {
        matches!(self.state(), Some(state @ State::Done { .. }) if state.is_since(since))
    }

    pub fn work(&mut self) {
        if !matches!(self.otherwise, Some(State::Working { .. })) {
            self.otherwise = Some(State::working());
        }
    }

    fn become_one(&mut self, state: Option<State>) -> Vec<ClientId> {
        match state {
            Some(State::Working { .. }) => self.work(),
            state => self.otherwise = state,
        }
        self.asks.drain(..).map(|ask| ask.hook).collect()
    }
}
