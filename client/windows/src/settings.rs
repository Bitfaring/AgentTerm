//! What the window remembers of itself.

use std::{
    collections::{BTreeMap, BTreeSet, HashMap},
    fs, io,
    path::PathBuf,
};

use agentterm_protocol::ui::Area;
use serde::{Deserialize, Serialize};

pub const FONT_SIZE: f32 = 15.0;
const FONT_SIZES: std::ops::RangeInclusive<f32> = 8.0..=40.0;
const SIDEBAR_WIDTHS: std::ops::RangeInclusive<f32> = 180.0..=420.0;
const RIGHT_WIDTHS: std::ops::RangeInclusive<f32> = 220.0..=900.0;
const BOTTOM_HEIGHTS: std::ops::RangeInclusive<f32> = 120.0..=700.0;

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Settings {
    pub font_size: f32,
    pub has_sidebar: bool,
    pub sidebar_width: f32,
    /// Left, top, right and bottom on the desktop when it is not maximized.
    pub place: Option<[i32; 4]>,
    pub is_maximized: bool,
    /// The views the user has moved to another area than their plugin's.
    pub places: BTreeMap<String, Area>,
    /// The view each area shows, of those that show one or none.
    pub shown: HashMap<Area, String>,
    /// Those in the side bar whose content is seen.
    pub unfolded: BTreeSet<String>,
    pub right_width: f32,
    pub bottom_height: f32,
    #[serde(skip)]
    file: PathBuf,
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            font_size: FONT_SIZE,
            has_sidebar: true,
            sidebar_width: 232.0,
            place: None,
            is_maximized: false,
            places: BTreeMap::new(),
            shown: HashMap::new(),
            unfolded: BTreeSet::new(),
            right_width: 340.0,
            bottom_height: 260.0,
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
        let mut settings = Self {
            file,
            ..read.unwrap_or_default()
        };
        settings.set_font_size(settings.font_size);
        settings.set_sidebar_width(settings.sidebar_width);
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

    pub fn set_font_size(&mut self, size: f32) {
        self.font_size = size.clamp(*FONT_SIZES.start(), *FONT_SIZES.end());
    }

    pub fn set_sidebar_width(&mut self, width: f32) {
        self.sidebar_width = width.clamp(*SIDEBAR_WIDTHS.start(), *SIDEBAR_WIDTHS.end());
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
        settings.save().unwrap();
        assert_eq!(Settings::load(file.clone()), settings);
        fs::write(&file, r#"{"fontSize": 900, "sidebarWidth": 1}"#).unwrap();
        let settings = Settings::load(file.clone());
        assert_eq!((settings.font_size, settings.sidebar_width), (40.0, 180.0));
        fs::write(&file, "{").unwrap();
        assert_eq!(Settings::load(file.clone()).font_size, FONT_SIZE);
        fs::remove_dir_all(file.parent().unwrap()).unwrap();
    }
}
