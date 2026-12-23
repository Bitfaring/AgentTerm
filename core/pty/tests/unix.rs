//! Real programs on a real pseudo terminal.
#![cfg(unix)]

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
    fn sh(script: &str) -> Self {
        Self::with(script, &[])
    }

    fn with(script: &str, env: &[(&str, Option<&str>)]) -> Self {
        let Started {
            process,
            input,
            mut output,
        } = start(&Launch {
            program: "/bin/sh".into(),
            args: vec!["-c".into(), script.into()],
            env: env
                .iter()
                .map(|(name, value)| (name.into(), value.map(Into::into)))
                .collect(),
            cwd: "/usr".into(),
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
        Self {
            process,
            input,
            output: receiver,
            seen: String::new(),
        }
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
            let left = deadline.saturating_duration_since(Instant::now());
            match self.output.recv_timeout(left) {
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
    let (code, output) = Session::sh("echo first; pwd; echo last; exit 7").finish();
    assert_eq!(code, 7);
    assert_eq!(output, "first\r\n/usr\r\nlast\r\n");
    assert_eq!(Session::sh("kill -TERM $$").finish().0, 128 + 15);
}

#[test]
fn what_is_typed_reaches_it_in_vietnamese_too() {
    let mut session = Session::sh("read line; echo \"[$line]\"");
    session.write("Tiếng Việt\r");
    session.wait_for("[Tiếng Việt]");
    assert_eq!(session.finish().0, 0);
}

#[test]
fn the_environment_is_changed_as_asked() {
    let changes = [("AGENTTERM_TEST", Some("a value")), ("CARGO_PKG_NAME", None)];
    let (_, output) = Session::with("echo \"[$AGENTTERM_TEST] [$CARGO_PKG_NAME]\"", &changes).finish();
    assert_eq!(output, "[a value] []\r\n");
}

#[test]
fn a_resize_is_seen_by_the_program() {
    let mut session = Session::sh("trap 'stty size; exit' WINCH; stty size; while :; do sleep 0.05; done");
    session.wait_for("24 80");
    session.process.resize(47, 11).unwrap();
    session.wait_for("11 47");
    assert_eq!(session.finish().0, 0);
}

/// Which it is not where the terminal is not the program's own.
#[test]
fn control_c_stops_what_runs() {
    let mut session =
        Session::sh("trap 'echo stopped; exit 3' INT; echo ready; while :; do sleep 0.05; done");
    session.wait_for("ready");
    session.write("\x03");
    session.wait_for("stopped");
    assert_eq!(session.finish().0, 3);
}

#[test]
fn hanging_up_ends_it_and_what_it_runs() {
    let mut session = Session::sh("sleep 600 & echo \"<$!>\"; wait");
    session.wait_for(">");
    let child: i32 = session.seen[1..session.seen.find('>').unwrap()].parse().unwrap();
    let started = Instant::now();
    session.process.hang_up();
    assert_eq!(session.finish().0, 128 + 1);
    // SAFETY: only asks whether it is there.
    while unsafe { libc::kill(child, 0) } == 0 {
        assert!(started.elapsed() < PATIENCE, "it still runs");
        thread::sleep(Duration::from_millis(10));
    }
}

#[test]
fn one_that_does_not_listen_is_ended_for_it() {
    let mut session = Session::sh("trap '' HUP; echo ready; while :; do sleep 0.05; done");
    session.wait_for("ready");
    session.process.hang_up();
    assert_eq!(session.finish().0, 128 + 9);
}

/// Hanging up after the end must reach nobody, as another program may have its number.
#[test]
fn hanging_up_once_more_does_nothing() {
    let session = Session::sh("exit 0");
    let process = session.process.clone();
    session.finish();
    process.hang_up().join().unwrap();
}

#[test]
fn what_it_leaves_behind_does_not_hold_up_its_end() {
    let started = Instant::now();
    let (code, output) = Session::sh("trap '' HUP; sleep 15 & echo done").finish();
    assert_eq!((code, output.as_str()), (0, "done\r\n"));
    assert!(started.elapsed() < Duration::from_secs(10));
}

#[test]
fn a_program_that_is_not_there_is_said_so() {
    let launch = Launch {
        program: "/nowhere/nothing".into(),
        args: vec![],
        env: vec![],
        cwd: "/usr".into(),
        cols: 80,
        rows: 24,
    };
    assert_eq!(start(&launch).err().unwrap().kind(), std::io::ErrorKind::NotFound);
}
