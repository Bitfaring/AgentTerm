//! The few functions that carry JSON over the edge of a WebAssembly module. A text is a place and
//! a length; where one number has to say both, the place is its upper half.

use crate::Host;

#[link(wasm_import_module = "agentterm")]
unsafe extern "C" {
    /// Does what the text asks for, and answers with one made in [`room`].
    fn call(place: u32, length: u32) -> u64;
}

pub fn host() -> Host {
    std::panic::set_hook(Box::new(|info| {
        let words = info.payload();
        let words = words.downcast_ref::<&str>().copied();
        let words = words.or_else(|| info.payload().downcast_ref::<String>().map(String::as_str));
        let place = info.location().map_or(String::new(), |place| {
            format!(" ({}:{})", place.file(), place.line())
        });
        let reason = format!("{}{place}", words.unwrap_or("It broke."));
        ask(serde_json::json!({ "broke": { "reason": reason } })
            .to_string()
            .as_bytes());
    }));
    Host::new(|call| ask(&call))
}

fn ask(text: &[u8]) -> Vec<u8> {
    // SAFETY: the host reads the text before it returns, and gives a place from `room`.
    let answer = unsafe { call(text.as_ptr() as u32, text.len() as u32) };
    taken((answer >> 32) as u32, answer as u32)
}

/// Memory for the host to write in. It comes back through [`taken`].
pub fn room(length: u32) -> u32 {
    Box::into_raw(vec![0u8; length as usize].into_boxed_slice()).cast::<u8>() as u32
}

pub fn taken(place: u32, length: u32) -> Vec<u8> {
    let slice = std::ptr::slice_from_raw_parts_mut(place as *mut u8, length as usize);
    // SAFETY: made by `room` with this length, and given back once.
    unsafe { Box::from_raw(slice) }.into_vec()
}

/// Stays until the next one is given: the host reads it as soon as it has the place.
pub fn give(answer: Vec<u8>) -> u64 {
    std::thread_local! {
        static GIVEN: std::cell::RefCell<Vec<u8>> = const { std::cell::RefCell::new(Vec::new()) };
    }
    GIVEN.with_borrow_mut(|given| {
        *given = answer;
        (given.as_ptr() as u64) << 32 | given.len() as u64
    })
}
