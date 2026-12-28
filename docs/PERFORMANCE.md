# Performance and memory

What AgentTerm costs in the heavy cases (#21), measured rather than guessed,
so that a later change can be compared with these figures, and the
thresholds each has to meet.

## How they are taken

`scripts/test/measure.sh` runs `clients/Tests/AgentTermHostTests/PerformanceMeasurements.swift`,
which makes each case in a folder of its own (a session of 10,000 lines, 400
conversations of an agent, a host with a state folder and port of its own),
times each the shortest of
three tries, and prints `MEASURE <case>: <figure>`. Nothing fails on a
figure. `CONFIGURATION=release scripts/test/measure.sh` measures the build users
run. The figures below were taken on 2026-11-13 on the owner's MacBook Pro
(Apple silicon), with other work running. The
cases of git, files and the editor went with those parts of the app in 0.16.0;
what was measured of them is in this file's history.

## Thresholds

Approved by the owner on 2026-11-13, aiming at smooth rather than merely
fast enough: 16 ms is one frame at 60 Hz, under 100 ms feels at once, and
what takes longer works in the background while the window keeps
answering. What is over its threshold is fixed for 0.6.0.

| What | Threshold |
|---|---|
| The window, on the Mac and the iPhone | its main thread never held up more than 16 ms; heavy work in the background |
| Attaching to a session with 10,000 lines | no other session held up more than 16 ms: written out off the queue the sessions use |
| A session writing 12,000 lines at once | taken in within 50 ms |
| 400 conversations of an agent looked through, to name its sessions | within 300 ms |
| The host at rest | at most 30 MB |
| Each idle session in the host | at most 1 MB |
| After 200 sessions, or tabs, opened and closed | nothing leaked (`leaks`), and what the process has allocated (`heap`) no more than 15% over what it was once the first 20 had come and gone: the pages the allocator keeps after a peak are not counted, growing with every session would be |
| A message to the iPhone or another Mac | at most 256 KB; more is sent in parts |

## Figures, before the fixes

| Case | Debug | Release | Threshold | Over it? |
|---|---|---|---|---|
| A session writing fast: 12,000 lines (1.2 MB) taken in | 173 ms | 10 ms | within 50 ms | no |
| Attaching to a session with 10,000 lines: its screen written out | 848 ms, 1 MB sent | 81 ms | no other session held up more than 16 ms | **yes**: it is written out on the queue all the host's work goes through |
| 400 conversations of 80 lines: looked through | 361 ms | 197 ms | within 300 ms | no |
| The host at rest, no session | 16 MB | 15 MB | at most 30 MB | no |
| The host with 20 idle sessions | 23 MB, 326 KB each | 20 MB, 280 KB each | at most 1 MB for each idle session | no |
| The host after 100 sessions opened and ended | 25 MB, +50% from at rest | 24 MB, +61% | back to within 10% | **yes**, to be looked at with `leaks` and `vmmap` |

## After the first fixes

Taken again on 2026-11-13, release build, after: messages larger than 256 KB
are sent in pieces; and commands are started with `posix_spawn` and waited for with `waitpid`,
since Foundation's `Process` took some 70 ms to start one and see it end
(five runs of `/usr/bin/true`: 342 ms before, 5 ms after).

| Case | Before | After | Threshold |
|---|---|---|---|
| The host after 200 sessions opened and ended | +61% of its resident size | nothing leaked; 445 KB allocated after the first 20, 479 KB after 200 (+8%) | met |
| Attaching to a session with 10,000 lines: another client waits | 89 ms, its screen written out on the queue every session uses | 0 ms: written out on the session's own queue (82 ms there) | met |

## The host's memory

Taken on 2026-11-13, release build. The host at rest holds 3 MB of its own
(15 MB resident, most of it libraries every process shares). Twenty idle
sessions take some 280 KB each. Once they end, `leaks` finds nothing
leaked, yet the host holds 8 MB: in the allocator's small regions, nearly
all of it free (95%) and kept for later. Asking the allocator to hand it
back (`malloc_zone_pressure_relief`) changed nothing. The threshold was
"within 10% of where it started", which any peak of sessions breaks; it is
now that nothing leaks and that more sessions do not make it grow (PERF-8).
After 200 sessions, in four runs, it held 9, 11, 13 and 9 MB of its own,
nothing leaked each time, and what it had allocated hardly moved: 445 KB
after the first 20, 479 KB after 200. The rest is free pages the allocator
keeps, more or fewer from one run to the next. The threshold, as the owner
decided, is on what is allocated (`heap`), not on those pages (PERF-8).

## Scrolling on the iPhone

Taken on 2026-11-13 on the simulator "iPhone Air" (`SCROLL=only
scripts/test/test-ios.sh "iPhone Air"`, PERF-6): a terminal of 5,000 lines, a fast
swipe, and the app's processor work while it coasts, five times. The
simulator does not report late frames; a phone does.

| | Drawn on the processor | Drawn on the GPU |
|---|---|---|
| Processor time while it coasts | 0.78 s | 0.57 s |
| Instructions | 7.2 billion | 2.2 billion |
| The coast | 2.43 s | 2.42 s |

A long session is opened with 500 lines above the screen rather than all of
it, and the rest comes a page at a time as it is scrolled up (HIST-6).

## The Mac app's main thread

Taken on 2026-11-14 with a debug build (`MEASURE=1 scripts/test/test-mac.sh
MainThreadMeasurements`, PERF-10). The app notes each time its main thread
took longer than a frame, 16 ms, to answer (`MainThreadWatch`, which runs
only when measuring); the test does one thing, leaves the app alone, and
reads what was noted. The threshold is that it is never held up longer
than 16 ms.

| What | Before | After | Over 16 ms still |
|---|---|---|---|
| At rest, the window open | once, 24 ms | never; in one run of five twice, the longest 49 ms | now and then |
| A session on show writing 12,000 lines at once | once, 20 ms | once or twice, the longest 20 to 28 ms | **yes**, by 12 ms at most |

The figures are of a debug build; those of a release build are below. The
iPhone app's main thread was not measured.

## What the Mac app and its host weigh

Taken on 2026-12-26, a release build of the app and a debug build of the
host, with nothing else running (`MEASURE=1 RELEASE_APP=1 scripts/test/test-mac.sh
testWhatTheAppWeighs`, PERF-14). Memory is what Activity Monitor shows; the
processor is the share of one core. "Before" is 0.16.0 without PERF-15.

| Case | The app before | The app after | The host |
|---|---|---|---|
| No session | 34 MB, 0.05% | 35 MB, 0.05% | 4 MB, 0.02% |
| Ten sessions of 20,000 lines, one on show | **254 MB**, 0.03% | **111 MB**, 0.04% | 104 MB, 0.09% |
| Each of the ten looked at, then a while after | not taken | 209 MB, then 144 MB | 114 MB |
| One out of sight writing 500 lines a second, after those | 257 MB, 0.9% | 141 MB, 0.8% | 116 MB, 1.5% |

With the writing session on show the app's share was anything from 0.8% to
13% from run to run, for the same build: it follows how much of the window is
seen, which this does not control. No figure of that case is to be compared.

The host's figures above are with SwiftTerm as its emulator. With
libghostty-vt, which packs the lines above the screen:

| Case (2026-12-27, the same machine) | The host with SwiftTerm | With libghostty-vt |
|---|---|---|
| No session | 4 MB, 0.02% | 4 MB, 0.02% |
| Ten sessions of 20,000 lines, one on show | 104 MB, 0.09% | **27 MB**, 0.07% |
| A while after each of the ten was looked at | 114 MB | 33 MB, 0.14% |
| One out of sight writing 500 lines a second, after those | 116 MB, 1.5% | 33 MB, 1.2% |

Of ten sessions of 10,000 lines of about 155 bytes each, release build: the
screens alone take 25 MB instead of 118, and one is written out for a client
that attaches in 3 ms, 6 when its lines are packed, instead of 69. Behind a
full screen program it takes 8 ms instead of 67. Packing 10,000 lines takes
up to 7 ms on the session's own queue, and nothing when they already are.

The main thread was never held up over 16 ms, at rest or while a session on
show wrote 12,000 lines at once (release build, the same day).

The host, release build, the same day: 10 MB resident with no session; 12,000
lines taken in within 6 ms; a session of 10,000 lines attached to in 57 ms,
19 ms of it on the queue the sessions share, another client answered after 6.

## The Mac app drawing its own terminals (PERF-16, PERF-17)

Taken on 2026-12-27 with release builds of the app and the host, a window of
1440 by 860 points on a display of two pixels a point, nothing else running.
"PR #348" is the app in Rust that was tried and left: one process and a
window of 80 by 24, measured by its own script on the same Mac. Its figures
are what these are held against.

"One picture" is the first of the Mac's own drawing, a picture as large as
the terminal; "now" is with the picture in strips of four rows, and what came
while the window was put together taken in before the first picture (PERF-19,
PERF-20). The two were measured in turn on the same day.

| Case | With SwiftTerm | One picture | Now, in strips | PR #348 |
|---|---|---|---|---|
| `cat` of 100,000 lines | 0.32 s | 0.11 to 0.13 s | **0.12 s** | 0.12 to 0.14 s |
| One empty session on show | 74 MB, the host 4 | 51 MB, the host 4 | **38 MB**, the host 4 | 29 MB, in a smaller window |
| Each further empty session, out of sight | 0 MB, the host +0.1 | +0.6 MB, the host +0.1 | +0.6 MB, the host +0.1 | +4.6 MB |
| 10,000 lines on show, at rest, in all | 107 MB, the host 11 | 52 MB, the host 10 | **52 MB**, the host 10 | not taken |
| Five such sessions looked at in turn | not taken | not taken | 61 MB | not taken |
| Ten sessions of 20,000 lines, one on show | 111 MB | 63 MB, the host 14 | **58 MB**, the host 14 | not taken |
| The one on show writing 500 lines a second, after those | not to be compared | 89 MB, 4.5% of a core | **65 MB, 1.7%** | not taken |
| 100,000 lines, all kept | not taken | 74 MB in all | 65 MB in all | +22 MB |
| 200 tabs opened and closed | not taken | +0.7 MB (1%), the host 0 | **0 MB**, the host 0 | +6.8% |
| Wake-ups a second, 6 s after a session came | 2.7, the host 1.8 | 0.8 to 1.4, the host 0.8 to 1.0 | 1.3 to 1.4, the host 0.8 to 0.9 | 0.4 to 0.8, after 5 s |
| The same, 16 s after | not taken | 0.3 to 0.4, the host 0.4 to 0.5 | **0.2 to 0.4**, the host 0.3 to 0.4 | not taken |
| A key to its echo drawn: median, 99th percentile | not taken | 1.2 to 1.4 ms, 1.8 to 4.4 | **1.2 ms, 1.8 to 3.2** | 2.2 ms, 4 to 12 |
| The app's share of it, 99th percentile | not taken | 0.5 to 1.4 ms | 0.8 to 1.2 ms | 0.2 ms |
| Start to the first screen: median | not taken | 217 to 223 ms | **187 to 195 ms**, 221 in one run | 125 to 135 ms |

- An echo is "drawn" when the picture with it was handed to macOS, not when
  the display lit up; PR #348 took the time the display was given it.
- **The start was not as fast as PR #348's**, and could not be while the window
  was SwiftUI's (it is AppKit's since 0.17.0, #372): an app with an empty window of the same kind takes 133 ms to
  show it here, one with AppKit alone 81. Leaving out any one part of the
  window (the toolbar, the list, the menus) changed little.
- **A full screen of long lines takes what it took**: every strip then has
  something in it. What is saved is what is empty or short, and drawing again
  what was only scrolled.
- Of the 38 MB with an empty session, the app's own code holds less than one;
  the rest is what SwiftUI and AppKit take for a window, its toolbar, menus
  and symbols. With no session at all the app takes 34 MB.

## Beside macOS's Terminal

Taken on 2026-12-28, macOS 27.3, Terminal 2.15 with its own default profile,
AgentTerm a release build. Memory as Activity Monitor counts it, the shells
and programs not counted on either side; AgentTerm's is the app and the host
together. The windows were not of one size, which display each was on (of one or two
pixels a point) was not noted, and a time of `cat` is until the
program was done writing, not until the last line was drawn.

| Case | Terminal | AgentTerm |
|---|---|---|
| One empty window | 45 MB | 42 MB |
| Six empty sessions | 187 MB in tabs, 119 in windows | 46 MB |
| Ten sessions of 20,000 lines | 306 MB in tabs, 187 in windows | 69 MB |
| One on show writing 500 lines a second, after those | 232 MB, 7.7% of a core (windows) | 84 MB, 3.6% |
| `cat` of 100,000 lines | 0.22 to 0.23 s | 0.07 to 0.09 s |
| Wake-ups a second, one empty session at rest | 1.4 to 1.8 | 0.7 |

Of an empty window: one made with AppKit alone takes 14 MB, one of SwiftUI
with a line of text 19. The app took 33 with no session while its window was
SwiftUI's.

### The window made with AppKit (#372)

Two release builds of 2026-12-28, one after the other on the MacBook's own
display, not in front: the last one with SwiftUI's window (`5dcc234`) and the
one with AppKit's. One run each, of `MEASURE=1 RELEASE_APP=1 BEHIND=1
scripts/test/test-mac.sh MainThreadMeasurements`. Memory is the app and the host
together; Terminal's is that of the table above.

| Case | Terminal | SwiftUI's window | AppKit's window |
|---|---|---|---|
| No session | not taken | 37 MB | **29 MB** |
| One empty session | 45 MB | 41.3 MB | **30.3 MB** |
| Each further empty session | not taken | +0.9 MB | **+0.3 MB** |
| Ten sessions of 20,000 lines, one on show | 187 to 306 MB | 71 MB | **50 MB** |
| A while after each of the ten was looked at | not taken | 82 MB | **65 MB** |
| One on show writing 500 lines a second, after those | 232 MB, 7.7% of a core | 83 MB, 3.8% | **66 MB**, 4.1% |
| Agents at work, after 71 s (PERF-21) | not taken | 52 MB | **37 MB** |
| Start to the first screen: median of 7 | not taken | 217 ms | **166 ms** |
| A key to its echo drawn: median, 99th percentile | not taken | 1.40 ms, 2.31 | 1.23 ms, 2.14 |
| `cat` of 100,000 lines | 0.22 to 0.23 s | 0.08 to 0.09 s | 0.08 to 0.09 s |
| Wake-ups a second at rest, the app and the host | 1.4 to 1.8 | 0.4 | 0.5 |
| The main thread held up over 16 ms | not taken | never | never |

The processor's share while a session writes is the same within what one run
tells: the drawing of the terminal did not change. One key of the run with
AppKit's window took 25 ms to its echo; the cause is not known.

Most of what is left is macOS's: of the 28 MB weighed on two displays, some
12 were its tables for converting colours to a display (84 of 140 KB each).
Giving the window one colour space halved their number and saved nothing, and
`malloc_zone_pressure_relief` had nothing to give back.

With SwiftUI's window, three sessions that draw as an agent does, looked at in turn (PERF-21): 43 MB
after 10 s, 45 after 21, 45 after 72.

### What stays of what was closed (PERF-23, PERF-24, #374)

Everything the window opens, opened and closed 21 times over (a notice, a tab,
a split, Settings, the pairing sheet, the window itself), a debug build:

| After | The app holds | Allocated (`heap`) |
|---|---|---|
| 9 rounds | 50.9 MB | 21.6 MB |
| 15 rounds | 51.1 MB | 21.7 MB |
| 21 rounds | 51.1 MB | 21.6 MB |

`leaks` finds nothing. Two things were found on the way:

- A closed connection to the host could stay, with the last messages it
  brought: 6.5 KB in an app that had run for 11 hours.
- Each code of the pairing sheet left a surface of CoreImage's, which keeps
  them as long as the app runs; the code was drawn again every second. It is
  now drawn once, and without CoreImage: the filter's own picture is read. (Drawn
  once but still by CoreImage, 6 rounds left 6 more, of 16 KB of addresses
  each and next to no memory.)

### The same on the iPhone (PERF-25, #376)

Every screen opened and closed (two terminals each round, a folder looked
for, Settings, the Macs switched), a debug build in the simulator "iPhone
Air", iOS 27.3:

| After | The app holds | Allocated (`heap`) |
|---|---|---|
| 2 rounds | 52.5 MB | 34.0 MB |
| 12 rounds | 51.8 MB | 33.8 MB |

Each terminal used to leave the clock SwiftTerm draws by, five observers and
what they hold: SwiftTerm is to be told when a terminal is let go of for good,
and was not.

What is left is Apple's, some KB for each terminal opened: SwiftUI's
`userActivity` leaves 1.8 KB (`leaks`: 3.6 KB after 2 rounds, 42.8 KB after
12), and iOS frees no `UIInputView`, one of which SwiftTerm makes for each
terminal.

## The agents' files, looked at every 6 seconds (PERF-22)

While an agent runs, the host lists its folder's conversations to name the
session. It read every file each time: on a Mac with 140 sessions of Codex
198 ms of work every 6 seconds, some 2% of a core for as long as the agent
was open. What was read of a file is now kept until the file changes
(`FileCache`).

| Case, release build, 2026-12-28 | Read each time | Nothing changed since |
|---|---|---|
| 400 conversations of 80 lines | 135 ms | 4 ms |
| A real history, 140 files of Codex, 101 of Claude Code | 198 ms | 1 to 2 ms |

## Not measured yet

These need what a test on this Mac does not have, and are still to do for
#21:

- **The iPhone, and a Mac showing another Mac**, for every case above: what
  is sent, how large, and whether the app stays usable meanwhile. They get
  everything through the host, so the size above (1 MB for an attach) is what they receive.
- **A slow link**: the same over a weak connection.
- **Memory over a day or more** of the app and the host left running with
  sessions that keep writing; and the Mac app's own memory after switching
  between Macs.
- **The main thread of the iPhone app**; the Mac app's is above.

## A program that prints without end (PERF-12, #270, #327)

`AGENTTERM_MEASURE=1 swift test --filter testTheHostsMemoryWithAClientThatDoesNotRead`
(`MEASURE_READS=1` for a client that reads): the real host, a session running
`yes`, its footprint every 10 seconds for 30 s, then 30 s more with the
program stopped. On 2026-11-23:

| Build | Client | 0 s | 10 s | 30 s | stopped, 30 s after |
|---|---|---|---|---|---|
| before #270 | does not read | 115 MB | 579 MB | the host was gone | |
| #270 only | reads | 42 MB | 158 MB | 391 MB | 276 MB |
| #270 and #327 | reads | 24 MB | 25 MB | 26 MB | 25 MB |
| #270 and #327 | does not read | 47 MB | 47 MB | 47 MB | 47 MB |

The first growth was what waited for a client that does not read (#270);
the second, what waited for the session's screen emulator, which is slower
than such a program (#327): the program now waits for it.
