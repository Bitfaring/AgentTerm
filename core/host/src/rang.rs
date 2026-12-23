//! What a program says to the terminal, not on it: a text for the user (`ESC ] 9 ; text BEL`, as
//! Codex and others do), and a shell its folder (see [`crate::shell`]). It may come in pieces, as
//! all output does.

use std::path::PathBuf;

const ESCAPE: u8 = 0x1b;
const BELL: u8 = 0x07;
/// Longer than any text for a notification.
const LONGEST: usize = 4096;

#[derive(Debug, PartialEq)]
pub enum Heard {
    Text(String),
    Folder(PathBuf),
}

pub struct Ringing {
    /// What the session's own shell says before its folder.
    folder: Vec<u8>,
    /// What came after `ESC ]`, while one is on its way.
    begun: Option<Vec<u8>>,
    is_escape: bool,
}

impl Ringing {
    /// With an empty mark no folder is heard.
    pub fn new(mark: String) -> Self {
        let folder = if mark.is_empty() {
            Vec::new()
        } else {
            format!("7703;{mark};").into_bytes()
        };
        Self {
            folder,
            begun: None,
            is_escape: false,
        }
    }

    pub fn hear(&mut self, mut bytes: &[u8]) -> Vec<Heard> {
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
                    rang.extend(told(text, &self.folder));
                    self.begun = None;
                }
                // Something else started in the middle of it.
                Some(_) if was_escape => self.begun = (byte == b']').then(Vec::new),
                Some(_) if byte == ESCAPE => {}
                Some(text) => {
                    text.push(byte);
                    if text.len() > LONGEST || !could_be(text, TELLS) && !could_be(text, &self.folder) {
                        self.begun = None;
                    }
                }
            }
        }
        rang
    }
}

const TELLS: &[u8] = b"9;";

fn could_be(text: &[u8], wanted: &[u8]) -> bool {
    text.iter().zip(wanted).all(|(is, wanted)| is == wanted)
}

fn told(text: &[u8], folder: &[u8]) -> Option<Heard> {
    if let Some(path) = text.strip_prefix(folder).filter(|_| !folder.is_empty()) {
        let path = std::str::from_utf8(path).ok()?;
        let is_path = !path.chars().any(char::is_control) && PathBuf::from(path).is_absolute();
        return is_path.then(|| Heard::Folder(path.into()));
    }
    let text = String::from_utf8_lossy(text.strip_prefix(TELLS)?);
    // `9;4;1;50` is no text but a progress bar, and the other numbers are commands too.
    let is_command = text
        .split_once(';')
        .is_some_and(|(first, _)| !first.is_empty() && first.bytes().all(|byte| byte.is_ascii_digit()));
    let text: String = text.chars().filter(|c| !c.is_control()).collect();
    (!is_command && !text.trim().is_empty()).then_some(Heard::Text(text))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn new() -> Ringing {
        Ringing::new("secret".into())
    }

    fn text(text: &str) -> Heard {
        Heard::Text(text.into())
    }

    #[test]
    fn a_text_is_heard_whole_and_in_pieces() {
        let output = b"\x1b[1mhi\x1b]9;Turn done\x07 \x1b]0;title\x07\x1b]9;\xc3\xa9\x1b\\$ ";
        let wanted = [text("Turn done"), text("é")];
        assert_eq!(new().hear(output), wanted);
        let mut ringing = new();
        let heard: Vec<_> = output.iter().flat_map(|byte| ringing.hear(&[*byte])).collect();
        assert_eq!(heard, wanted);
    }

    #[test]
    fn what_is_no_text_is_not_heard() {
        let output = b"\x1b]9;4;1;50\x07\x1b]99;x\x07\x1b]9;cut \x1b[m off\x07\x1b]9;\x07";
        assert_eq!(new().hear(output), []);
    }

    #[test]
    fn only_the_shell_itself_says_its_folder() {
        let path = if cfg!(windows) { "C:\\a b;c" } else { "/a b;c" };
        let say = |mark: &str, path: &str| format!("\x1b]7703;{mark};{path}\x07");
        let heard = |ringing: &mut Ringing, said: String| ringing.hear(said.as_bytes());
        assert_eq!(
            heard(&mut new(), say("secret", path)),
            [Heard::Folder(path.into())]
        );
        for (mark, path) in [
            ("", path),
            ("guess", path),
            ("secret", "not/whole"),
            ("secret", ""),
        ] {
            assert_eq!(heard(&mut new(), say(mark, path)), [], "{mark} {path}");
        }
        assert_eq!(heard(&mut Ringing::new(String::new()), say("", path)), []);
    }
}
