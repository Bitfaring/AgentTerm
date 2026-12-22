use std::collections::{HashMap, HashSet};

use agentterm_protocol::TermSize;

pub type ClientId = u64;

/// Decides the size of a session several clients look at.
///
/// A terminal has one size, but a window and a phone rarely agree. The client being used wins:
/// whichever last took control or typed. Watching, or having one's own window resized, never takes
/// the size from the client in use, or an app left open somewhere would keep resizing what a phone
/// types in. When the client in use leaves, its size stays until somebody uses the session again.
#[derive(Default)]
pub struct SizeArbiter {
    /// From least to most recently active.
    order: Vec<ClientId>,
    sizes: HashMap<ClientId, TermSize>,
    used: HashSet<ClientId>,
    /// The client in use left: its size is kept.
    holding: bool,
    size: Option<TermSize>,
}

impl SizeArbiter {
    pub fn driver(&self) -> Option<ClientId> {
        if self.holding {
            None
        } else {
            self.order.last().copied()
        }
    }

    /// Whose terminal answers the program's questions.
    pub fn answerer(&self) -> Option<ClientId> {
        self.order.last().copied()
    }

    pub fn clients(&self) -> &[ClientId] {
        &self.order
    }

    pub fn size(&self) -> Option<TermSize> {
        self.size
    }

    /// The client uses the session, at this size. True when the session's size changed, as below.
    pub fn take_control(&mut self, client: ClientId, size: TermSize) -> bool {
        self.sizes.insert(client, size.clamped());
        self.promote(client)
    }

    /// The client started watching, or its own size changed.
    pub fn update(&mut self, client: ClientId, size: TermSize) -> bool {
        if self.sizes.insert(client, size.clamped()).is_none() {
            // Behind everyone already there.
            self.order.insert(0, client);
        }
        !self.holding && self.recompute()
    }

    /// The client typed.
    pub fn activity(&mut self, client: ClientId) -> bool {
        self.sizes.contains_key(&client) && self.driver() != Some(client) && self.promote(client)
    }

    pub fn remove(&mut self, client: ClientId) -> bool {
        if self.driver() == Some(client) && self.used.contains(&client) {
            self.holding = true;
        }
        self.order.retain(|other| *other != client);
        self.sizes.remove(&client);
        self.used.remove(&client);
        !self.holding && self.recompute()
    }

    fn promote(&mut self, client: ClientId) -> bool {
        self.holding = false;
        self.used.insert(client);
        self.order.retain(|other| *other != client);
        self.order.push(client);
        self.recompute()
    }

    fn recompute(&mut self) -> bool {
        let wanted = self.driver().and_then(|driver| self.sizes.get(&driver).copied());
        if wanted.is_none() || wanted == self.size {
            return false;
        }
        self.size = wanted;
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const WINDOW: TermSize = TermSize { cols: 180, rows: 48 };
    const PHONE: TermSize = TermSize { cols: 48, rows: 30 };

    #[test]
    fn watching_never_takes_the_size() {
        let mut arbiter = SizeArbiter::default();
        assert!(arbiter.update(1, WINDOW));
        assert!(!arbiter.update(2, PHONE));
        assert_eq!((arbiter.driver(), arbiter.size()), (Some(1), Some(WINDOW)));
    }

    #[test]
    fn the_client_that_types_takes_it() {
        let mut arbiter = SizeArbiter::default();
        arbiter.update(1, WINDOW);
        arbiter.update(2, PHONE);
        assert!(arbiter.activity(2));
        assert_eq!((arbiter.driver(), arbiter.size()), (Some(2), Some(PHONE)));
        assert!(!arbiter.activity(2));
        assert!(arbiter.take_control(1, WINDOW));
    }

    #[test]
    fn a_phone_put_away_leaves_its_size() {
        let mut arbiter = SizeArbiter::default();
        arbiter.update(1, WINDOW);
        arbiter.take_control(2, PHONE);
        assert!(!arbiter.remove(2));
        assert_eq!((arbiter.driver(), arbiter.answerer()), (None, Some(1)));
        assert_eq!(arbiter.size(), Some(PHONE));
        assert!(arbiter.activity(1));
        assert_eq!(arbiter.size(), Some(WINDOW));
    }

    #[test]
    fn one_that_only_watched_hands_it_on() {
        let mut arbiter = SizeArbiter::default();
        arbiter.update(1, PHONE);
        arbiter.update(2, WINDOW);
        assert!(arbiter.remove(1));
        assert_eq!((arbiter.driver(), arbiter.size()), (Some(2), Some(WINDOW)));
    }
}
