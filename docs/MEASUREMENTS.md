# Measurements

Figures taken for the decisions of [DESIGN.md](DESIGN.md). Each says when, on what, and how to take it again.

## M0: the two emulators (2026-12-19)

MacBook Pro (Apple silicon), macOS 27.3, release build, other work running. Grid 120 × 40. Memory is the
process's physical footprint (`ri_phys_footprint`, Activity Monitor's "Memory"), each case in a fresh process.
The workload is generated (logs, coloured output, Vietnamese prose, box drawing, wide characters and emoji),
about 160 bytes a line. Taken with `cargo run --release -p at-bench` in `core/`.

libghostty-vt 1.1.0 (tag `vt-1.1.0`, commit `58deb5f`, built by `scripts/build-libghostty-vt.sh`, Zig 0.17.1,
ReleaseFast) against `alacritty_terminal` 0.26.0.

| | libghostty-vt | alacritty_terminal |
|---|---|---|
| Throughput | 523 MiB/s | 270 MiB/s |
| 12,000 lines (1.84 MiB) at once | 3.7 ms | 7.1 ms |
| One empty session | 0.06 MiB | 0.28 MiB |
| Ten empty sessions | 0.28 MiB | 2.69 MiB |
| One session, 10,000 lines | 10.3 MiB, **2.5 MiB compressed** | 32.0 MiB, cannot compress |
| One session, 100,000 lines | 101.8 MiB, **20.9 MiB compressed** | 318.4 MiB, cannot compress |
| Ten sessions, 10,000 lines each | 102.1 MiB, **23.8 MiB compressed** | 320.1 MiB |

- libghostty-vt reports its own grid memory (`GHOSTTY_TERMINAL_DATA_MEMORY_USAGE`), which matched the process
  figure: 101.6 MiB before compressing, 19.8 MiB after, for 100,000 lines.
- It limits scrollback by lines and by bytes, and prunes whole pages (about 400 KB), so it keeps a little more
  than a line limit. Its default byte limit is 10,000 bytes, which is one page in practice.
- The C API of 1.1.0 is not that of the third-party Rust crate `libghostty-vt` 0.2.2, which pins a pre-1.0
  commit that needs Zig 0.15.2. Our bindings are generated from the 1.1.0 headers (`at-ghostty-sys`).

## M0: macOS Terminal (2026-12-19)

Terminal.app of macOS 27.3, measured while the owner's own four windows were open (it was not quit), so the
figures are what one more window adds, with the owner's activity as noise. Profile "Clear Dark", scrollback
limit not set in its preferences. The same workload files, shown with `cat` in a new window
(`at-bench gen <lines> <file>`).

| | Terminal.app |
|---|---|
| Process with the owner's four windows | 345 MiB (165 MiB of it IOSurface: window buffers) |
| One more empty window | +24.6 MiB |
| 10,000 lines shown in it | +2.5 MiB more |
| 100,000 lines more (after clearing scrollback) | +26.2 MiB more |
| After closing that window | not given back (385 MiB) |
| 100,000 lines (15.4 MiB) shown with `cat`, window 120 columns | 0.61 s, 0.62 s, 0.62 s (`/usr/bin/time -p`, three runs): about 25 MiB/s |

Not yet measured: Ghostty, Alacritty and iTerm2 (not installed), and Terminal.app on its own, its input latency,
idle wake-ups and launch time.

Decision taken on these figures (2026-12-19): libghostty-vt is the emulator (DESIGN.md, D2). `alacritty_terminal`
was removed from the core afterwards; it is in the history at `faa7b77` to measure again.

## M1, first run of the macOS app (2026-12-19)

AgentTerm.app built by `scripts/build-macos.sh` (release, 1.8 MB bundle), SF Mono 12 pt, window 80x24 unless said,
MacBook Pro, macOS 27.3. Memory is `phys_footprint` from `footprint -p`, each run in a fresh process. Output is
written to the shell's terminal device from outside (`cat file > /dev/ttysNNN`): the same bytes a `cat` inside
the shell sends, without typing through the owner's input method.

| | Terminal.app (above) | AgentTerm, M1 first run | Budget |
|---|---|---|---|
| `cat` 100,000 lines (15.4 MiB), 120 columns | 0.61–0.62 s | 0.10–0.16 s (five runs over two builds) | 0.15 s |
| Process with one window | not measured alone | 29 MiB | |
| One more window | +24.6 MiB | +13 MiB (7.3 MiB of it two drawables) | 8 MiB |
| 10,000 lines, idle | +2.5 MiB | +4 MiB | 2.5 MiB |
| 100,000 lines, idle, scrollback not limited | +26.2 MiB | +19 MiB (175 MiB at peak, before compression) | 22 MiB |
| Memory back after closing a window | none | 8 of 13 MiB | all but 2 MiB |
| A new tab beside one (the other hidden) | not measured | +6 MiB | 0.5 MiB a hidden tab |
| Idle wake-ups | not measured | about 0.25 a second (`top` IDLEW) | 0 |

Scrollback in AgentTerm is limited to 10 MB a tab by default (DESIGN section 6); the 100,000-line row was run with
`AGENTTERM_SCROLLBACK_BYTES` set high, as Terminal.app keeps every line by default.

What the figures point at:

- A window's two drawables are 3.7 MiB each at 80x24 on a Retina screen. A hidden tab now drops its Metal layer.
  Next: keep one surface at rest.
- About 5 MiB of `Malloc Small` per window stays dirty after the window closes, although live allocations grow by
  only 0.6 MiB a window (`heap`). `malloc_zone_pressure_relief` after idle compression and on close does not give
  it back. Where the transient allocations come from is not found yet.

Not measured yet: key latency, launch time, Terminal.app's idle wake-ups (it was not running).
