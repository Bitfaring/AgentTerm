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
