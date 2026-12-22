//! Tells what a terminal sends by itself from what a person types.
//!
//! Every client that shows a session has a terminal, and each answers the program's questions and
//! reports its focus. Such an answer is not use of the session, and the program is given one
//! client's only.

const ESCAPE: u8 = 0x1b;

/// True when the bytes are nothing but what a terminal sends by itself.
pub fn is_reply(bytes: &[u8]) -> bool {
    let mut rest = bytes;
    while !rest.is_empty() {
        match reply_length(rest) {
            Some(length) => rest = &rest[length..],
            None => return false,
        }
    }
    !bytes.is_empty()
}

fn reply_length(bytes: &[u8]) -> Option<usize> {
    if bytes[0] != ESCAPE {
        return None;
    }
    match bytes.get(1)? {
        b'[' => control_length(&bytes[2..]).map(|length| length + 2),
        // Colors and features are reported as OSC, DCS and APC strings.
        kind @ (b']' | b'P' | b'_') => string_length(&bytes[2..], *kind == b']').map(|length| length + 2),
        _ => None,
    }
}

fn control_length(bytes: &[u8]) -> Option<usize> {
    let parameters = bytes.iter().take_while(|b| (0x30..=0x3f).contains(*b)).count();
    let intermediates = bytes[parameters..]
        .iter()
        .take_while(|b| (0x20..=0x2f).contains(*b))
        .count();
    let end = parameters + intermediates;
    let last = bytes.get(end)?;
    let (parameters, intermediates) = (&bytes[..parameters], &bytes[parameters..end]);
    let marker = parameters.first().filter(|b| b"?>=<".contains(b)).copied();
    let is_reply = match last {
        // The cursor's place. F3 is sent without a second number.
        b'R' => parameters.contains(&b';') || marker.is_some(),
        b'c' => marker.is_some(),
        b'n' | b't' => !parameters.is_empty(),
        b'y' => intermediates == b"$",
        // The keyboard protocol's state; without the mark it is a key.
        b'u' => marker == Some(b'?'),
        // Focus: the window's, not the hands'.
        b'I' | b'O' => end == 0,
        b'M' | b'm' => marker == Some(b'<') && only_passes_over(&parameters[1..]),
        _ => false,
    };
    is_reply.then_some(end + 1)
}

/// A mouse report of the pointer moving with no button held. A click or the wheel is use.
fn only_passes_over(parameters: &[u8]) -> bool {
    let code = parameters
        .split(|b| *b == b';')
        .next()
        .and_then(|code| std::str::from_utf8(code).ok()?.parse().ok());
    code.is_some_and(|code: u32| code & 32 != 0 && code & 3 == 3 && code & 64 == 0)
}

fn string_length(bytes: &[u8], bell_ends_it: bool) -> Option<usize> {
    bytes.iter().enumerate().find_map(|(index, byte)| match byte {
        0x07 if bell_ends_it => Some(index + 1),
        &ESCAPE if bytes.get(index + 1) == Some(&b'\\') => Some(index + 2),
        _ => None,
    })
}

#[cfg(test)]
mod tests {
    use super::is_reply;

    #[test]
    fn what_a_terminal_sends_by_itself() {
        for reply in [
            &b"\x1b[12;40R"[..],
            b"\x1b[?62;4c",
            b"\x1b[>0;10;1c",
            b"\x1b[0n",
            b"\x1b[?2026;2$y",
            b"\x1b[?1u",
            b"\x1b[I",
            b"\x1b[O\x1b[I",
            b"\x1b]11;rgb:0000/0000/0000\x07",
            b"\x1bP>|SwiftTerm 1.2\x1b\\",
            b"\x1b[<35;10;5M",
        ] {
            assert!(is_reply(reply), "{:?}", String::from_utf8_lossy(reply));
        }
    }

    #[test]
    fn what_a_person_does() {
        for typed in [
            &b"a"[..],
            b"",
            b"\x1b",
            b"\r",
            b"\x1b[A",
            b"\x1bOP",
            b"\x1b[1;2R\x1b[A",
            b"\x1b[<0;10;5M",
            b"\x1b[<64;10;5M",
            b"\x1b[97;5u",
            b"\x1b[200~text\x1b[201~",
            b"\x1b[0nls",
        ] {
            assert!(!is_reply(typed), "{:?}", String::from_utf8_lossy(typed));
        }
    }
}
