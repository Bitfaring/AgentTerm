//! An agent in a session: what it is doing, and what it waits to hear from the user.

use crate::{
    Event,
    state::{State, Typed},
};

/// A question, and the hook that waits to bring the answer.
struct Ask {
    /// `None` for one that is answered in the session only.
    hook: Option<u64>,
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
    pub fn hear(&mut self, now: f64, hook: Option<u64>, event: Event) -> Vec<u64> {
        match event {
            Event::Asks { mut state, subject } => {
                // An answer names its question by the time.
                while self.asks.iter().any(|ask| ask.state.since() == state.since()) {
                    state.later();
                }
                self.asks.push(Ask { hook, state, subject });
                Vec::new()
            }
            Event::Works { after: Some(subject) } => {
                self.work(now);
                let answered = self.asks.iter().position(|ask| ask.subject == subject);
                answered
                    .and_then(|index| self.asks.remove(index).hook)
                    .into_iter()
                    .collect()
            }
            Event::Works { after: None } => self.become_one(Some(State::working(now))),
            Event::Is(state) => self.become_one(Some(state)),
            Event::Idles if matches!(self.state(), Some(State::Done { .. }) | None) => Vec::new(),
            Event::Idles => self.become_one(Some(State::done(now, None))),
            Event::Ends => self.become_one(None),
        }
    }

    /// Someone typed in the session itself.
    pub fn typed(&mut self, now: f64, text: &str) -> Vec<u64> {
        let is_working = matches!(self.otherwise, Some(State::Working { .. }));
        match Typed::read(text) {
            // Its turn may be over, and then it says nothing more.
            Typed::Stop if is_working || !self.asks.is_empty() => self.become_one(None),
            Typed::Answer if !self.asks.is_empty() => {
                self.work(now);
                self.asks.remove(0).hook.into_iter().collect()
            }
            _ => Vec::new(),
        }
    }

    /// Ends the wait for the question of that time, and says who brings the answer.
    pub fn take_ask(&mut self, now: f64, since: f64) -> Option<u64> {
        let index = self.asks.iter().position(|ask| ask.state.since() == since)?;
        self.work(now);
        self.asks.remove(index).hook
    }

    pub fn work(&mut self, now: f64) {
        if !matches!(self.otherwise, Some(State::Working { .. })) {
            self.otherwise = Some(State::working(now));
        }
    }

    fn become_one(&mut self, state: Option<State>) -> Vec<u64> {
        match state {
            Some(State::Working { since }) => self.work(since),
            state => self.otherwise = state,
        }
        self.asks.drain(..).filter_map(|ask| ask.hook).collect()
    }
}
