//! Find: the library's search over the screen and scrollback. The match the user is on becomes
//! the selection, so it is drawn highlighted and can be copied.

use super::{Ghostty, check};
use at_ghostty_sys as ffi;

/// Where a search stands, for a "3 of 12" find bar.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct SearchState {
    pub total: usize,
    /// Of the selected match, counted from the newest; None when nothing is selected.
    pub index: Option<usize>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SearchStep {
    /// Toward older output (up), the way a search from the prompt goes.
    Older,
    Newer,
}

impl Ghostty {
    fn search_handle(&mut self) -> ffi::GhosttySearch {
        if let Some(search) = self.search {
            return search;
        }
        let mut search: ffi::GhosttySearch = std::ptr::null_mut();
        // SAFETY: a null allocator selects the library's default; the search reads this terminal,
        // which outlives it (freed in `end_search` or before the terminal in Drop).
        check(
            unsafe { ffi::ghostty_search_new(std::ptr::null(), &mut search, self.raw) },
            "search_new",
        );
        self.search = Some(search);
        search
    }

    fn search_state(&self, search: ffi::GhosttySearch) -> SearchState {
        let mut total = 0usize;
        let mut index = 0usize;
        unsafe {
            ffi::ghostty_search_get(
                search,
                ffi::GhosttySearchData::GHOSTTY_SEARCH_DATA_TOTAL_MATCHES,
                (&raw mut total).cast(),
            );
            let has_index = ffi::ghostty_search_get(
                search,
                ffi::GhosttySearchData::GHOSTTY_SEARCH_DATA_SELECTED_INDEX,
                (&raw mut index).cast(),
            ) == ffi::GhosttyResult::GHOSTTY_SUCCESS;
            SearchState {
                total,
                index: has_index.then_some(index),
            }
        }
    }

    /// Looks for `needle` (plain text) and selects the newest match.
    pub fn search(&mut self, needle: &str) -> SearchState {
        if needle.is_empty() {
            self.end_search();
            return SearchState::default();
        }
        let search = self.search_handle();
        let value = ffi::GhosttyString {
            ptr: needle.as_ptr(),
            len: needle.len(),
        };
        unsafe {
            check(
                ffi::ghostty_search_set(
                    search,
                    ffi::GhosttySearchOption::GHOSTTY_SEARCH_OPT_NEEDLE,
                    (&raw const value).cast(),
                ),
                "search_set needle",
            );
            check(ffi::ghostty_search_run(search), "search_run");
        }
        self.search_step(SearchStep::Older)
    }

    /// Moves to the next match in `step`'s direction, wrapping around at the end.
    pub fn search_step(&mut self, step: SearchStep) -> SearchState {
        let Some(search) = self.search else {
            return SearchState::default();
        };
        // Output may have arrived since: let the search see it before moving.
        unsafe { check(ffi::ghostty_search_run(search), "search_run") };
        let moved = unsafe {
            match step {
                SearchStep::Older => ffi::ghostty_search_select_next(search),
                SearchStep::Newer => ffi::ghostty_search_select_prev(search),
            }
        };
        if moved == ffi::GhosttyResult::GHOSTTY_SUCCESS {
            let mut selection: ffi::GhosttySelection = unsafe { std::mem::zeroed() };
            let found = unsafe {
                ffi::ghostty_search_get(
                    search,
                    ffi::GhosttySearchData::GHOSTTY_SEARCH_DATA_SELECTED_MATCH,
                    (&raw mut selection).cast(),
                )
            };
            if found == ffi::GhosttyResult::GHOSTTY_SUCCESS {
                self.install_selection(Some(&selection));
            }
        } else {
            self.clear_selection();
        }
        self.search_state(search)
    }

    /// Closes the find bar's search and frees what it held.
    pub fn end_search(&mut self) {
        if let Some(search) = self.search.take() {
            unsafe { ffi::ghostty_search_free(search) };
        }
    }
}
