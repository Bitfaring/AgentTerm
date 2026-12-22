//! What a program has the terminal tell the user: `ESC ] 9 ; text BEL`, as Codex and others do.
//! It may come in pieces, as all output does.

const ESCAPE: u8 = 0x1b;
const BELL: u8 = 0x07;
/// Longer than any text for a notification.
const LONGEST: usize = 4096;

#[derive(Default)]
pub struct Ringing {
    /// What came after `ESC ]`, while one is on its way.
    begun: Option<Vec<u8>>,
    is_escape: bool,
}

impl Ringing {
    pub fn hear(&mut self, mut bytes: &[u8]) -> Vec<String> {
        let mut rang = Vec::new();
        while !bytes.is_empty() {
            if self.begun.is_none() && !self.is_escape {
                // Most output has none, and is only looked through.
                let Some(at) = bytes.iter().position(|byte| *byte == ESCAPE) else {
                    break;
                };
                self.is_escape = true;
                bytes = &bytes[at + 1..];
                continue;
            }
            let (byte, rest) = (bytes[0], &bytes[1..]);
            bytes = rest;
            let was_escape = std::mem::replace(&mut self.is_escape, byte == ESCAPE);
            match &mut self.begun {
                None if byte == b']' => self.begun = Some(Vec::new()),
                None => {}
                Some(text) if byte == BELL || (was_escape && byte == b'\\') => {
                    rang.extend(told(text));
                    self.begun = None;
                }
                // Something else started in the middle of it.
                Some(_) if was_escape => self.begun = (byte == b']').then(Vec::new),
                Some(_) if byte == ESCAPE => {}
                Some(text) => {
                    text.push(byte);
                    if text.len() > LONGEST || !could_be_told(text) {
                        self.begun = None;
                    }
                }
            }
        }
        rang
    }
}

const TELLS: &[u8] = b"9;";

fn could_be_told(text: &[u8]) -> bool {
    text.iter().zip(TELLS).all(|(is, wanted)| is == wanted)
}

fn told(text: &[u8]) -> Option<String> {
    let text = String::from_utf8_lossy(text.strip_prefix(TELLS)?);
    // `9;4;1;50` is no text but a progress bar, and the other numbers are commands too.
    let is_command = text
        .split_once(';')
        .is_some_and(|(first, _)| !first.is_empty() && first.bytes().all(|byte| byte.is_ascii_digit()));
    let text: String = text.chars().filter(|c| !c.is_control()).collect();
    (!is_command && !text.trim().is_empty()).then_some(text)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_text_is_heard_whole_and_in_pieces() {
        let output = b"\x1b[1mhi\x1b]9;Turn done\x07 \x1b]0;title\x07\x1b]9;\xc3\xa9\x1b\\$ ";
        assert_eq!(Ringing::default().hear(output), ["Turn done", "é"]);
        let mut ringing = Ringing::default();
        let heard: Vec<_> = output.iter().flat_map(|byte| ringing.hear(&[*byte])).collect();
        assert_eq!(heard, ["Turn done", "é"]);
    }

    #[test]
    fn what_is_no_text_is_not_heard() {
        let output = b"\x1b]9;4;1;50\x07\x1b]99;x\x07\x1b]9;cut \x1b[m off\x07\x1b]9;\x07";
        assert_eq!(Ringing::default().hear(output), [""; 0]);
    }
}
