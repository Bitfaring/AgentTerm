//! The window split in two halves, beside each other or one above the other, each with tabs of its own.

use agentterm_model::Side;
use agentterm_protocol::SessionId;
use serde::{Deserialize, Serialize};

use crate::{
    desk::{Desk, Next, Program},
    rect::Rect,
};

/// A half keeps this part of the room at least.
const SMALLEST: f32 = 0.15;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Axis {
    SideBySide,
    Stacked,
}

#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Split {
    pub axis: Axis,
    /// Of the room, for the half that is at the left or above.
    pub share: f32,
    pub first: Side,
}

/// What is in a half, beside the tabs of its sessions.
#[derive(Default)]
pub struct Half {
    /// The views opened in the place of the terminal, and the one that is there now.
    pub opened: Vec<String>,
    pub center: Option<String>,
    /// The session that was on screen, and where among the tabs.
    pub last: Option<(SessionId, usize)>,
    /// What the core was told of it.
    pub was_in_front: Option<bool>,
}

impl Desk {
    pub fn side(&self) -> Side {
        self.side
    }

    pub fn split(&self) -> Option<Split> {
        self.split
    }

    /// The halves there are, from the left or the top.
    pub fn sides(&self) -> &'static [Side] {
        match (self.split.map(|split| split.first), self.side) {
            (Some(Side::First), _) => &[Side::First, Side::Second],
            (Some(Side::Second), _) => &[Side::Second, Side::First],
            (None, Side::First) => &[Side::First],
            (None, Side::Second) => &[Side::Second],
        }
    }

    pub fn is_there(&self, side: Side) -> bool {
        self.split.is_some() || side == self.side
    }

    /// The half with the buttons that split: that at the window's upper right corner.
    pub fn is_at_the_corner(&self, side: Side) -> bool {
        let is_beside = self.split.is_some_and(|split| split.axis == Axis::SideBySide);
        let sides = self.sides();
        side == if is_beside { sides[1] } else { sides[0] }
    }

    pub fn half_on(&self, side: Side) -> &Half {
        &self.halves[side as usize]
    }

    pub(crate) fn half(&mut self) -> &mut Half {
        &mut self.halves[self.side as usize]
    }

    pub(crate) fn is_empty(&self, side: Side) -> bool {
        self.tabs_on(side).next().is_none() && self.halves[side as usize].opened.is_empty()
    }

    /// The user goes on in that half.
    pub fn turn_to(&mut self, side: Side) {
        if self.split.is_some() {
            self.side = side;
        }
    }

    /// Nothing is split off from an empty window.
    pub fn can_split(&self) -> bool {
        self.split.is_some() || (self.is_connected() && self.folder.is_some() && !self.is_empty(self.side))
    }

    /// With a new terminal in the other half. Split like that already, the window is one again.
    pub fn split_by(&mut self, axis: Axis) -> Option<Next> {
        let can_split = self.can_split();
        match &mut self.split {
            Some(split) if split.axis == axis => {
                self.join();
                None
            }
            Some(split) => {
                split.axis = axis;
                None
            }
            None if can_split => {
                self.split = Some(Split {
                    axis,
                    share: 0.5,
                    first: self.side,
                });
                self.side = self.side.other();
                self.start(Program::Terminal)
            }
            None => None,
        }
    }

    pub fn set_share(&mut self, share: f32) {
        if let Some(split) = &mut self.split {
            split.share = share.clamp(SMALLEST, 1.0 - SMALLEST);
        }
    }

    /// All that is open goes on in the half in use.
    fn join(&mut self) {
        self.split = None;
        let side = self.side;
        self.own.values_mut().for_each(|there| *there = side);
        let other = std::mem::take(&mut self.halves[side.other() as usize]);
        let half = self.half();
        half.opened.extend(other.opened);
        if half.center.is_none() && half.last.is_none() {
            half.center = other.center;
        }
    }

    pub(crate) fn leave_if_empty(&mut self, side: Side) {
        if self.split.is_some() && self.is_empty(side) {
            self.side = side.other();
            self.join();
        }
    }

    /// Where the halves are in `area`, with `line` between them.
    pub fn places(&self, area: Rect, line: f32) -> Vec<(Side, Rect)> {
        let Some(split) = self.split else {
            return vec![(self.side, area)];
        };
        let Rect { x, y, w, h } = area;
        let (first, second) = if split.axis == Axis::SideBySide {
            let width = ((w - line) * split.share).round();
            let rest = Rect::new(x + width + line, y, (w - width - line).max(0.0), h);
            (Rect::new(x, y, width, h), rest)
        } else {
            let height = ((h - line) * split.share).round();
            let rest = Rect::new(x, y + height + line, w, (h - height - line).max(0.0));
            (Rect::new(x, y, w, height), rest)
        };
        vec![(split.first, first), (split.first.other(), second)]
    }
}
