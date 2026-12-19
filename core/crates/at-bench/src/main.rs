//! M0 measurements of the emulators (docs/DESIGN.md, section 2, "Settled only by measuring").
//!
//!   at-bench                  run every case for every emulator, each in a process of its own
//!   at-bench case <emulator> <case> [args]   one case, in this process (used by the above)
//!
//! Memory is the process's physical footprint (`ri_phys_footprint`, what Activity Monitor shows as
//! "Memory"), taken before and after, in a fresh process per case so cases cannot disturb each
//! other. Output is generated, not recorded, so every run feeds the same bytes.

use at_vt::{Emulator, EmulatorOptions, GridSize};
use std::process::Command;
use std::time::{Duration, Instant};

const COLS: u16 = 120;
const ROWS: u16 = 40;
const MIB: f64 = 1024.0 * 1024.0;

fn main() {
    let args: Vec<String> = std::env::args().collect();
    match args.get(1).map(String::as_str) {
        Some("case") => run_case(&args[2], &args[3], &args[4..]),
        // Writes the same workload to a file, to `cat` in another terminal and compare.
        Some("gen") => {
            let lines: u64 = args[2].parse().expect("a number of lines");
            std::fs::write(&args[3], workload(lines, 100)).expect("write workload");
        }
        None => run_all(),
        Some(other) => {
            eprintln!(
                "unknown command {other}: run without arguments, or `case <emulator> <case> [args]`"
            );
            std::process::exit(2);
        }
    }
}

// ---------------------------------------------------------------------------------------------
// The workload: lines like those of a build, a log, an agent's answer, in English and Vietnamese.

/// A small deterministic generator, so every run and every emulator get the same bytes.
struct Lcg(u64);

impl Lcg {
    fn next(&mut self) -> u64 {
        self.0 = self
            .0
            .wrapping_mul(6364136223846793005)
            .wrapping_add(1442695040888963407);
        self.0 >> 33
    }
    fn pick<'a>(&mut self, items: &[&'a str]) -> &'a str {
        items[(self.next() as usize) % items.len()]
    }
}

const WORDS: &[&str] = &[
    "compiling",
    "request",
    "handler",
    "session",
    "buffer",
    "render",
    "frame",
    "terminal",
    "socket",
    "error",
    "warning",
    "finished",
    "target",
    "release",
    "module",
    "function",
    "value",
    "cache",
];
const VIETNAMESE: &[&str] = &[
    "Tiếng",
    "Việt",
    "có",
    "dấu",
    "người",
    "dùng",
    "đang",
    "gõ",
    "chữ",
    "trên",
    "điện",
    "thoại",
    "máy",
    "tính",
    "nhanh",
    "nhẹ",
    "được",
    "không",
    "những",
    "thường",
    "xuyên",
];

/// Appends one line of at most `COLS` columns, ending in CR LF.
fn push_line(rng: &mut Lcg, index: u64, out: &mut Vec<u8>) {
    use std::io::Write;
    let kind = rng.next() % 20;
    let mut width = 0usize;
    match kind {
        // A log line: plain ASCII.
        0..=9 => {
            let _ = write!(
                out,
                "2026-12-19T10:{:02}:{:02}.{:03}Z INFO worker[{}] ",
                index / 60 % 60,
                index % 60,
                index % 1000,
                index % 32
            );
            width += 40;
            while width < 100 {
                let word = rng.pick(WORDS);
                let _ = write!(out, "{word}={} ", rng.next() % 10_000);
                width += word.len() + 6;
            }
        }
        // Coloured output: a compiler, `ls --color`, an agent's diff.
        10..=14 => {
            while width < 100 {
                let colour = 31 + rng.next() % 7;
                let word = rng.pick(WORDS);
                let _ = write!(
                    out,
                    "\x1b[1;{colour}m{word}\x1b[0m \x1b[38;5;{}m{}\x1b[0m ",
                    rng.next() % 256,
                    rng.next() % 1000
                );
                width += word.len() + 6;
            }
        }
        // Vietnamese prose.
        15..=17 => {
            while width < 100 {
                let word = rng.pick(VIETNAMESE);
                out.extend_from_slice(word.as_bytes());
                out.push(b' ');
                width += word.chars().count() + 1;
            }
        }
        // Box drawing, wide characters and emoji, as a TUI draws them.
        _ => {
            out.extend_from_slice("│ ".as_bytes());
            for _ in 0..12 {
                out.extend_from_slice(
                    rng.pick(&["日本語 ", "✅ ", "👍 ", "─── ", "█▌ ", "⠿ "])
                        .as_bytes(),
                );
            }
            out.extend_from_slice("│".as_bytes());
        }
    }
    out.extend_from_slice(b"\r\n");
}

fn workload(lines: u64, seed: u64) -> Vec<u8> {
    let mut rng = Lcg(seed);
    let mut out = Vec::with_capacity(lines as usize * 110);
    for i in 0..lines {
        push_line(&mut rng, i, &mut out);
    }
    out
}

/// Feeds `lines` generated lines a chunk at a time, so the workload itself is never all in memory.
fn feed_lines(emulator: &mut dyn Emulator, lines: u64, seed: u64) {
    let mut rng = Lcg(seed);
    let mut chunk = Vec::with_capacity(64 * 1024);
    for i in 0..lines {
        push_line(&mut rng, i, &mut chunk);
        if chunk.len() >= 60 * 1024 {
            emulator.feed(&chunk);
            chunk.clear();
        }
    }
    emulator.feed(&chunk);
}

// ---------------------------------------------------------------------------------------------
// Measuring.

fn phys_footprint() -> u64 {
    #[cfg(target_os = "macos")]
    {
        let mut info: libc::rusage_info_v4 = unsafe { std::mem::zeroed() };
        let result = unsafe {
            libc::proc_pid_rusage(libc::getpid(), libc::RUSAGE_INFO_V4, (&raw mut info).cast())
        };
        assert_eq!(result, 0, "proc_pid_rusage failed");
        info.ri_phys_footprint
    }
    #[cfg(not(target_os = "macos"))]
    {
        // Linux: resident set size from /proc, in pages.
        let statm = std::fs::read_to_string("/proc/self/statm").expect("read /proc/self/statm");
        let resident: u64 = statm
            .split_whitespace()
            .nth(1)
            .and_then(|v| v.parse().ok())
            .expect("statm");
        resident * unsafe { libc::sysconf(libc::_SC_PAGESIZE) } as u64
    }
}

fn new_emulator(name: &str, scrollback_lines: usize) -> Box<dyn Emulator> {
    at_vt::create(
        name,
        EmulatorOptions {
            size: GridSize {
                cols: COLS,
                rows: ROWS,
            },
            scrollback_lines,
            scrollback_bytes: usize::MAX,
        },
    )
    .unwrap_or_else(|| panic!("emulator {name} is not compiled in"))
}

fn best_of(runs: usize, mut run: impl FnMut() -> Duration) -> Duration {
    (0..runs).map(|_| run()).min().expect("at least one run")
}

/// One case. Prints `key=value` pairs on one line for the parent to read.
fn run_case(emulator: &str, case: &str, args: &[String]) {
    let arg = |i: usize| -> u64 { args[i].parse().expect("a number") };
    match case {
        // Bytes per second taken in, a large buffer fed in 64 KiB pieces.
        "throughput" => {
            let data = workload(200_000, 1);
            let elapsed = best_of(3, || {
                let mut e = new_emulator(emulator, 10_000);
                let start = Instant::now();
                for chunk in data.chunks(64 * 1024) {
                    e.feed(chunk);
                }
                start.elapsed()
            });
            println!("bytes={} seconds={:.6}", data.len(), elapsed.as_secs_f64());
        }
        // v1's case: 12,000 lines arriving at once.
        "burst" => {
            let data = workload(12_000, 2);
            let elapsed = best_of(5, || {
                let mut e = new_emulator(emulator, 10_000);
                let start = Instant::now();
                e.feed(&data);
                start.elapsed()
            });
            println!("bytes={} seconds={:.6}", data.len(), elapsed.as_secs_f64());
        }
        // Memory of `sessions` terminals with `lines` lines written to each, then compressed.
        "memory" => {
            let (sessions, lines) = (arg(0) as usize, arg(1));
            let before = phys_footprint();
            let mut emulators: Vec<Box<dyn Emulator>> = (0..sessions)
                .map(|_| new_emulator(emulator, (lines as usize).max(1)))
                .collect();
            let created = phys_footprint();
            for (i, e) in emulators.iter_mut().enumerate() {
                feed_lines(e.as_mut(), lines, 100 + i as u64);
            }
            let fed = phys_footprint();
            let kept = emulators[0].scrollback_len();
            let reported = emulators[0]
                .memory_usage()
                .map(|u| u.resident_bytes)
                .unwrap_or(0);
            let mut compression = "unsupported";
            for e in emulators.iter_mut() {
                compression = match e.compress_idle() {
                    at_vt::Compression::Complete => "complete",
                    at_vt::Compression::Pending => "pending",
                    at_vt::Compression::Unsupported => "unsupported",
                };
            }
            let compressed = phys_footprint();
            let reported_after = emulators[0]
                .memory_usage()
                .map(|u| u.resident_bytes)
                .unwrap_or(0);
            println!(
                "created={} fed={} compressed={} kept={} reported={} reported_after={} compression={}",
                created.saturating_sub(before),
                fed.saturating_sub(before),
                compressed.saturating_sub(before),
                kept,
                reported,
                reported_after,
                compression
            );
            drop(emulators);
        }
        other => panic!("unknown case {other}"),
    }
}

fn run_child(
    emulator: &str,
    case: &str,
    args: &[&str],
) -> std::collections::HashMap<String, String> {
    let exe = std::env::current_exe().expect("current exe");
    let output = Command::new(exe)
        .arg("case")
        .arg(emulator)
        .arg(case)
        .args(args)
        .output()
        .expect("run case");
    assert!(
        output.status.success(),
        "{emulator} {case} {args:?} failed: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    String::from_utf8_lossy(&output.stdout)
        .split_whitespace()
        .filter_map(|pair| {
            pair.split_once('=')
                .map(|(k, v)| (k.to_owned(), v.to_owned()))
        })
        .collect()
}

fn mib(bytes: &str) -> String {
    format!("{:.2}", bytes.parse::<f64>().unwrap_or(0.0) / MIB)
}

fn run_all() {
    if cfg!(debug_assertions) {
        eprintln!("note: a debug build; run `cargo run --release -p at-bench` for figures to keep");
    }
    let emulators = at_vt::available();
    println!("grid {COLS}x{ROWS}; memory is the process's physical footprint, MiB\n");

    println!("| emulator | throughput MiB/s | 12,000 lines (ms) |");
    println!("|---|---|---|");
    for e in &emulators {
        let t = run_child(e, "throughput", &[]);
        let b = run_child(e, "burst", &[]);
        let rate = t["bytes"].parse::<f64>().unwrap() / MIB / t["seconds"].parse::<f64>().unwrap();
        println!(
            "| {e} | {rate:.0} | {:.2} ({} MiB) |",
            b["seconds"].parse::<f64>().unwrap() * 1000.0,
            mib(&b["bytes"])
        );
    }

    println!(
        "\n| emulator | sessions | lines each | empty | written | after compress | lines kept | grid as the emulator reports it (1 session) | compression |"
    );
    println!("|---|---|---|---|---|---|---|---|---|");
    for (sessions, lines) in [(1, 0), (10, 0), (1, 10_000), (1, 100_000), (10, 10_000)] {
        for e in &emulators {
            let m = run_child(e, "memory", &[&sessions.to_string(), &lines.to_string()]);
            let reported = if m["reported"] == "0" {
                "n/a".to_owned()
            } else {
                format!("{} → {}", mib(&m["reported"]), mib(&m["reported_after"]))
            };
            println!(
                "| {e} | {sessions} | {lines} | {} | {} | {} | {} | {reported} | {} |",
                mib(&m["created"]),
                mib(&m["fed"]),
                mib(&m["compressed"]),
                m["kept"],
                m["compression"]
            );
        }
    }
}
