//! Real programs on a real ConPTY.
#![cfg(windows)]

use std::{
    io::{Read, Write},
    sync::mpsc::{self, Receiver},
    thread,
    time::{Duration, Instant},
};

use agentterm_pty::{Launch, Process, Started, start};

const PATIENCE: Duration = Duration::from_secs(20);

struct Session {
    process: Process,
    input: agentterm_pty::Input,
    output: Receiver<Vec<u8>>,
    seen: String,
}

impl Session {
    fn cmd(args: &[&str], env: &[(&str, Option<&str>)]) -> Self {
        let Started {
            process,
            input,
            mut output,
        } = start(&Launch {
            program: "C:\\Windows\\System32\\cmd.exe".into(),
            args: args.iter().map(Into::into).collect(),
            env: env
                .iter()
                .map(|(name, value)| (name.into(), value.map(Into::into)))
                .collect(),
            cwd: "C:\\Windows".into(),
            cols: 80,
            rows: 24,
        })
        .unwrap();
        let (sender, receiver) = mpsc::channel();
        thread::spawn(move || {
            let mut buffer = [0; 4096];
            while let Ok(count @ 1..) = output.read(&mut buffer) {
                if sender.send(buffer[..count].to_vec()).is_err() {
                    break;
                }
            }
        });
        let mut session = Self {
            process,
            input,
            output: receiver,
            seen: String::new(),
        };
        // A terminal answers when it is asked what it is; ConPTY waits for that before it starts.
        session.write("\x1b[?61c");
        session
    }

    fn write(&mut self, text: &str) {
        self.input.write_all(text.as_bytes()).unwrap();
    }

    fn wait_for(&mut self, text: &str) {
        let deadline = Instant::now() + PATIENCE;
        while !self.seen.contains(text) {
            let left = deadline.saturating_duration_since(Instant::now());
            match self.output.recv_timeout(left) {
                Ok(bytes) => self.seen.push_str(&String::from_utf8_lossy(&bytes)),
                Err(_) => panic!("{text:?} never came; there was {:?}", self.seen),
            }
        }
    }

    /// Everything until the output ends.
    fn finish(mut self) -> (i32, String) {
        let process = self.process.clone();
        let waiter = thread::spawn(move || process.wait().unwrap());
        let deadline = Instant::now() + PATIENCE;
        loop {
            match self
                .output
                .recv_timeout(deadline.saturating_duration_since(Instant::now()))
            {
                Ok(bytes) => self.seen.push_str(&String::from_utf8_lossy(&bytes)),
                Err(mpsc::RecvTimeoutError::Disconnected) => break,
                Err(mpsc::RecvTimeoutError::Timeout) => panic!("the output never ended: {:?}", self.seen),
            }
        }
        (waiter.join().unwrap(), self.seen)
    }
}

#[test]
fn a_program_ends_with_its_code_and_all_it_wrote() {
    let (code, output) = Session::cmd(&["/c", "echo first& cd& echo last& exit 7"], &[]).finish();
    assert_eq!(code, 7);
    assert!(
        output.contains("first") && output.contains("C:\\Windows") && output.contains("last"),
        "{output:?}"
    );
}

#[test]
fn what_is_typed_reaches_it_in_vietnamese_too() {
    let mut session = Session::cmd(&["/k", "prompt $G"], &[]);
    session.wait_for(">");
    session.write("echo Tiếng Việt\r");
    session.wait_for("Tiếng Việt\r\n");
    session.write("exit\r");
    assert_eq!(session.finish().0, 0);
}

#[test]
fn the_environment_is_changed_as_asked() {
    let changes = [("AGENTTERM_TEST", Some("a value")), ("Path", None)];
    let (_, output) = Session::cmd(&["/c", "echo [%AGENTTERM_TEST%] [%PATH%]"], &changes).finish();
    assert!(output.contains("[a value] [%PATH%]"), "{output:?}");
}

#[test]
fn a_resize_is_seen_by_the_program() {
    let mut session = Session::cmd(&["/k", "prompt $G"], &[]);
    session.wait_for(">");
    session.process.resize(47, 11).unwrap();
    session.write("mode con\r");
    session.wait_for("47");
    session.process.hang_up();
}

#[test]
fn hanging_up_ends_it() {
    let mut session = Session::cmd(&["/k", "prompt $G"], &[]);
    session.wait_for(">");
    let started = Instant::now();
    session.process.hang_up();
    session.finish();
    assert!(started.elapsed() < Duration::from_secs(10));
}

#[test]
fn a_program_that_is_not_there_is_said_so() {
    let launch = Launch {
        program: "C:\\nowhere\\nothing.exe".into(),
        args: vec![],
        env: vec![],
        cwd: "C:\\Windows".into(),
        cols: 80,
        rows: 24,
    };
    assert_eq!(start(&launch).err().unwrap().kind(), std::io::ErrorKind::NotFound);
}
