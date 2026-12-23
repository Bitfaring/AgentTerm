//! Keeps the computer from going to sleep by itself. Its display may, and a lid that is shut still
//! puts it to sleep.

#[cfg(windows)]
mod system {
    use windows_sys::Win32::System::Power::{ES_CONTINUOUS, ES_SYSTEM_REQUIRED, SetThreadExecutionState};

    pub const IS_KNOWN: bool = true;

    /// Holds for as long as the thread that asks for it runs.
    pub fn set(is_kept: bool) -> bool {
        let wanted = if is_kept { ES_SYSTEM_REQUIRED } else { 0 };
        // SAFETY: a plain call; 0 when it fails.
        unsafe { SetThreadExecutionState(ES_CONTINUOUS | wanted) != 0 }
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        #[test]
        fn the_computer_is_kept_awake_until_it_need_not_be() {
            // SAFETY: a plain call, which says what was asked for before.
            let was_kept = || unsafe { SetThreadExecutionState(ES_CONTINUOUS) } & ES_SYSTEM_REQUIRED != 0;
            assert!(set(true) && was_kept());
            assert!(set(true) && set(false) && !was_kept());
        }
    }
}

#[cfg(not(windows))]
mod system {
    pub const IS_KNOWN: bool = false;

    pub fn set(_is_kept: bool) -> bool {
        true
    }
}

pub use system::{IS_KNOWN, set};
