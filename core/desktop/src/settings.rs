//! What the window remembers of itself.

use std::{
    collections::{BTreeMap, HashMap},
    fs, io,
    path::PathBuf,
};

use agentterm_model::{State, cursors};
use agentterm_protocol::ui::{Area, View};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

use crate::folders::is_same;

/// Each system draws its own usual font, and one is larger than another at the same size.
pub const FONT_SIZE: f32 = if cfg!(windows) {
    15.0
} else if cfg!(target_os = "macos") {
    13.0
} else {
    14.0
};
const FONT_SIZES: std::ops::RangeInclusive<f32> = 8.0..=40.0;
const MOST_RECENT: usize = 8;
const LIST_WIDTHS: std::ops::RangeInclusive<f32> = 180.0..=420.0;
const RIGHT_WIDTHS: std::ops::RangeInclusive<f32> = 220.0..=900.0;
const BOTTOM_HEIGHTS: std::ops::RangeInclusive<f32> = 120.0..=700.0;

/// How the cursor looks where a program does not say.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum CursorShape {
    #[default]
    Block,
    Underline,
    Bar,
}

impl CursorShape {
    pub fn style(self) -> u8 {
        match self {
            Self::Block => cursors::BLOCK,
            Self::Underline => cursors::UNDERLINE,
            Self::Bar => cursors::BAR,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Settings {
    /// The family. The usual one when empty.
    pub font: String,
    pub font_size: f32,
    pub cursor: CursorShape,
    pub blinks: bool,
    /// Whether the system tells that a session needs the user, who is at another window.
    #[serde(alias = "flashes", alias = "bounces")]
    pub notifies: bool,
    /// Whether Option is Alt in the terminal, on a Mac.
    pub option_is_alt: bool,
    /// What the bar of places opens. Shut at first, as the panel is: a window begins as a terminal.
    pub is_list_open: bool,
    pub list_width: f32,
    pub is_panel_open: bool,
    /// Left, top, right and bottom on the desktop when it is not maximized. From 0 where a desktop
    /// does not say where a window is, and as a Mac counts, from the bottom.
    pub place: Option<[i32; 4]>,
    pub is_maximized: bool,
    /// The views the user has moved to another area than their plugin's.
    pub places: BTreeMap<String, Area>,
    /// The view each area shows, or did last.
    pub shown: HashMap<Area, String>,
    pub right_width: f32,
    pub bottom_height: f32,
    /// The folders opened on each computer, by its id, the last one first.
    pub recent: BTreeMap<String, Vec<String>>,
    #[serde(skip)]
    file: PathBuf,
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            font: String::new(),
            font_size: FONT_SIZE,
            cursor: CursorShape::Block,
            blinks: true,
            notifies: true,
            option_is_alt: true,
            is_list_open: false,
            list_width: 232.0,
            is_panel_open: false,
            place: None,
            is_maximized: false,
            places: BTreeMap::new(),
            shown: HashMap::new(),
            right_width: 340.0,
            bottom_height: 260.0,
            recent: BTreeMap::new(),
            file: PathBuf::new(),
        }
    }
}

impl Settings {
    /// As they were, or the usual ones: a file that cannot be read loses nothing of worth.
    pub fn load(file: PathBuf) -> Self {
        let read = fs::read(&file)
            .ok()
            .and_then(|json| serde_json::from_slice(&json).ok());
        let settings: Self = read.unwrap_or_default();
        Self {
            file,
            ..settings.within_bounds()
        }
    }

    /// With what `change` names, as JSON. None when it is not of settings.
    pub fn changed(&self, change: &str) -> Option<Self> {
        let mut all = serde_json::to_value(self).ok()?;
        let change: Map<String, Value> = serde_json::from_str(change).ok()?;
        all.as_object_mut()?.extend(change);
        let settings: Self = serde_json::from_value(all).ok()?;
        Some(Self {
            file: self.file.clone(),
            ..settings.within_bounds()
        })
    }

    fn within_bounds(self) -> Self {
        let mut settings = self;
        settings.set_font_size(settings.font_size);
        settings.set_list_width(settings.list_width);
        settings.set_right_width(settings.right_width);
        settings.set_bottom_height(settings.bottom_height);
        settings
    }

    pub fn save(&self) -> io::Result<()> {
        if let Some(folder) = self.file.parent() {
            fs::create_dir_all(folder)?;
        }
        fs::write(&self.file, serde_json::to_vec_pretty(self)?)
    }

    pub fn recent_on(&self, computer: &str) -> &[String] {
        self.recent.get(computer).map_or(&[], Vec::as_slice)
    }

    pub fn forget_folder(&mut self, computer: &str, folder: &str) {
        if let Some(recent) = self.recent.get_mut(computer) {
            recent.retain(|known| !is_same(known, folder));
        }
    }

    pub fn opened_folder(&mut self, computer: &str, folder: &str) {
        self.forget_folder(computer, folder);
        let recent = self.recent.entry(computer.into()).or_default();
        recent.insert(0, folder.into());
        recent.truncate(MOST_RECENT);
    }

    /// Where the user put the view, or else where its plugin does.
    pub fn area(&self, view: &View) -> Area {
        self.places.get(&view.id).copied().unwrap_or(view.area)
    }

    pub fn views<'a>(&self, area: Area, state: &'a State) -> Vec<&'a View> {
        let views = state.views.iter();
        views.filter(|view| self.area(view) == area).collect()
    }

    /// The view an area shows: the one chosen last, while it is there. The panel at the right has
    /// one whenever it is open.
    pub fn view<'a>(&self, area: Area, state: &'a State) -> Option<&'a View> {
        let there = self.views(area, state);
        let chosen = self.shown.get(&area);
        let found = there.iter().find(|view| Some(&view.id) == chosen).copied();
        match area {
            Area::Left => found.filter(|_| self.is_list_open),
            Area::Right if self.is_panel_open => found.or(there.first().copied()),
            Area::Right => None,
            _ => found,
        }
    }

    pub fn set_font_size(&mut self, size: f32) {
        self.font_size = size.clamp(*FONT_SIZES.start(), *FONT_SIZES.end());
    }

    pub fn set_list_width(&mut self, width: f32) {
        self.list_width = width.clamp(*LIST_WIDTHS.start(), *LIST_WIDTHS.end());
    }

    pub fn set_right_width(&mut self, width: f32) {
        self.right_width = width.clamp(*RIGHT_WIDTHS.start(), *RIGHT_WIDTHS.end());
    }

    pub fn set_bottom_height(&mut self, height: f32) {
        self.bottom_height = height.clamp(*BOTTOM_HEIGHTS.start(), *BOTTOM_HEIGHTS.end());
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn they_are_kept_and_never_out_of_bounds() {
        let file = std::env::temp_dir()
            .join(format!("agentterm-settings-{}", std::process::id()))
            .join("window.json");
        let mut settings = Settings::load(file.clone());
        assert_eq!(settings.font_size, FONT_SIZE);
        settings.set_font_size(20.0);
        settings.places.insert("git/changes".into(), Area::Bottom);
        settings.shown.insert(Area::Bottom, "git/changes".into());
        for number in 0..10 {
            settings.opened_folder("here", &format!("C:/{number}"));
        }
        settings.opened_folder("here", "c:/5");
        settings.forget_folder("here", "C:/9");
        assert_eq!(settings.recent_on("here")[..2], ["c:/5", "C:/8"]);
        assert_eq!(settings.recent_on("here").len(), MOST_RECENT - 1);
        assert!(settings.recent_on("there").is_empty());
        settings.save().unwrap();
        assert_eq!(Settings::load(file.clone()), settings);
        fs::write(&file, r#"{"fontSize": 900, "listWidth": 1, "flashes": false}"#).unwrap();
        let settings = Settings::load(file.clone());
        assert_eq!((settings.font_size, settings.list_width), (40.0, 180.0));
        assert!(!settings.notifies, "it had another name");
        fs::write(&file, "{").unwrap();
        assert_eq!(Settings::load(file.clone()).font_size, FONT_SIZE);
        fs::remove_dir_all(file.parent().unwrap()).unwrap();
    }
}
