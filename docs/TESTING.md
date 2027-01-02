# Testing AgentTerm

What AgentTerm does, case by case, and what checks each case. The list
follows `SPEC.md`. Each case says three things:

- **Input**: what there is before anything is done: the data, and the state
  the apps and the host are in.
- **Action or event**: what the user does, or what happens.
- **Expected response**: what has to be true afterwards.

The last column says what checks the case. A case marked "hand" is checked
by nothing automatic, which is where a bug can sit unnoticed.

## The layers

| Mark | Layer | Run with | Runs in CI |
|---|---|---|---|
| H | Host and protocol: a real host over a loopback WebSocket | `swift test` | yes |
| T | The iPhone's terminal on its own, in the simulator | `scripts/test/test-phone-terminal.sh` | yes |
| P | iPhone app in the simulator, against two throwaway hosts | `scripts/test/test-ios.sh` | no |
| L | iPhone app on its side | `LANDSCAPE=only scripts/test/test-ios.sh` | no |
| P (watch) | Apple Watch app in the simulator paired with that iPhone's | `WATCH=only scripts/test/test-ios.sh` | no |
| M | Mac app, driven through accessibility, against a throwaway host | `scripts/test/test-mac.sh` | no |
| X | Mac app and iPhone app together on one host | `scripts/test/test-both.sh` | no |
| W | The Windows app and host: their parts, and a client in Node.js against a real `agenttermd` | `clients/windows/scripts/build.ps1` | yes |
| hand | Only by hand so far | | |

In M a second device, a phone say, is played by a client that speaks the
protocol: the Mac app is real, the other device is not. In X both apps are
real.

M and X need the terminal they run in to be allowed under System Settings >
Privacy & Security > Accessibility. They press and read the app's own
elements, as VoiceOver does: no pointer is moved and no key is sent. The
Mac is left alone while they run: the app under test is in front, and when
another app comes to the front a menu it has open closes (#135), and what
it does only while in front stops. What was on screen when a test failed
names the app in front first, and says so when it is not the one under
test. A run of `scripts/test/test-mac.sh` stopped in the middle, by Control-C or by
`kill`, ends every app, host and helper its tests started (#179): left
behind, they kept a test's port, and a later run of that test met them.
When the tests are over, the script looks for anything of theirs still
running: the app under test, the bundle's processes (a host the bundled app
started by itself), a test's host. It names and
ends what it finds, and the run fails (#185). Such leftovers came from an
app whose window never came, for example with the screen locked: the test's
set-up stopped before the app was its `app`, so it was never quit, and once
the test's host was stopped it started a host of its own. Every app a test
starts is now kept from the moment it starts (`startDriver`). A test that puts something between the app and its
host (`SlowProxy`, `PortBlocker`) quits the app first and stops that thing
after (#203): `WaitingTests` stopped its proxy first, and the app, finding
its host gone, started one of its own on the proxy's port, which no one
stopped. Every test now checks, as it ends, that no program of the build
with its state folder is still running (TEST-9): one that is, is named and
ended, and the test fails. While a `SlowProxy` stands on the app's port,
the program the app finds listening there is the test runner itself
(`xctest`), not the app's own host. The app took any such program for
another copy's host and showed that banner, naming `xctest`, in every
picture of those tests, with a button that would have stopped the test
runner (#204); no other host, left behind or the installed app's, was
involved. Another copy's host is now an `agenttermd` only: for anything
else the app says the port is in use by that program, by its name, and
offers nothing that stops it (HOST-13). Run from a session of the installed app, the tests have that
session's own variables (`AGENTTERM_EVENTS`, `AGENTTERM_USAGE`), which reached every host, app and session they started
(#207). The test scripts now take every `AGENTTERM_` variable out of their
environment first, but the settings they document
(`scripts/lib/own-environment.sh`); what a test starts is given none of
the test runner's `AGENTTERM_` variables, only those the test sets
(`withoutAgentTerms`); and a host gives its sessions none of the session
it was started from (TEST-10, TEST-11). All
layers use state folders, ports, a home folder and preferences of their own,
and stand-in agents (small scripts) instead of the installed ones: the
installed app, its sessions, its paired devices and the user's accounts are
never touched.

## Running them

Everything is run from the root of the repository. Each script builds what
it needs first, prints one line per test, and on a failure says where the
full log is.

| To check | Run | Takes about |
|---|---|---|
| The host, the protocol and the shared code | `swift test` | 2 minutes |
| The Mac app | `scripts/test/test-mac.sh` | 5 minutes |
| The iPhone's terminal on its own | `scripts/test/test-phone-terminal.sh` | half a minute |
| The iPhone app | `scripts/test/test-ios.sh "iPhone Air"` | 5 minutes |
| The iPhone app on an iPad (#88) | `scripts/test/test-ios.sh "iPad Pro 13-inch (M5)"` | 7 minutes |
| The iPhone app on its side | `LANDSCAPE=only scripts/test/test-ios.sh "iPhone Air"` | a few minutes |
| What the iPhone app keeps of what was closed | `LEAK=only scripts/test/test-ios.sh "iPhone Air"` | 7 minutes |
| Both apps on one host | `scripts/test/test-both.sh "iPhone Air"` | 5 minutes |

**The iPhone's test could wait a minute at every step from the first
keyboard on** (2027-01-03). XCUITest was told that an animation of the app's
never ended; the app did no work (0% of a core) and no layer of its own was
animated, so nothing of it reaches the user. Launched again and again, it
came at the 4th launch on the iPhone Air's simulator with iOS 27.3 and at the
12th on the iPhone 17's. `IdleWaits` notices a wait that took its whole minute, says so in the
log (`MEASURE idle`), and has the later steps wait for the app and then 1.5 seconds, not for
its animations.

**A menu held the iPhone's test up for a minute at each step** (#65). A
row of the sessions' list can be dragged and has a menu, and for as long as
such a menu is open iOS keeps the app busy: XCUITest, which waits for the
app to be idle before and after every step for up to 60 seconds, waited
them out at the press that opens the menu and at the touch that picks from
it. With the row not draggable the same steps take two seconds; where the
drag is put (on the row or inside it, `onDrag` or `draggable`) makes no
difference. It is how iOS pairs a drag with a menu, not something the app
does, so the app is as it was and the test does not wait: its steps
around a menu run inside `IdleWaits.skipped` (`clients/ios/Tests/AgentTermUITests`),
which replaces the test runner's own wait while they run. The test went
from 13 minutes to 5. Should a later Xcode name that wait otherwise,
nothing is replaced and the steps wait as before; `IDLE=only
scripts/test/test-ios.sh` says which waits it found. Made once, a drag onto a
session of a group was lost in 2 of 10 runs on 2026-11-15; the groups,
and the steps that made their gestures again (`gesture`), were taken away
with them (#127). On the iPad, with the keyboard up, a
touch on an entry of the terminal's menu was lost too, now and then, and
the menu stayed open: the test puts the keyboard down before that menu
there. Why either touch is lost is #83's, still open.

**One test run at a time on a simulator** (#342). `test-ios.sh`,
`test-both.sh` and `screenshots.sh` each uninstall the app, reset the
simulator's keychain and launch the app again. Two of them on one simulator,
started from two sessions at once, killed each other's app at whatever step
it was ("Test crashed with signal kill"), a different one each run, and on
`main` too. Each now holds the simulator it uses for as long as it runs
(`hold_simulator`, `scripts/lib/simulator.sh`, a folder under `$TMPDIR` with
its pid): a second run is refused at once, naming the first, and a hold left
by a run that is gone is taken over. A run that fails says where its full log
is, also when nothing in the log matches what is looked for: before, with
`pipefail`, that `grep` ended the script first. Alone on the simulator the
iPhone test passed (2026-12-14).

**Runs of `test-ios.sh` beside each other** (2027-01-02) each take a simulator
and a lane: `LANE=1 ALLOW=only scripts/test/test-ios.sh "<another
simulator>"` has ports 100 further on. They build into one folder, one after
another (`hold_build`), and then run at the same time. Three at once took the
time of one on a Mac with 12 cores.

**The scripts ask for their ports first, and stop what a test's app
started** (#221). A Mac app that loses its host starts the one in its own
bundle, in a session of its own, so it is nobody's child. `test-both.sh`
stopped its app and its host at the same moment: an app that had not ended
yet could start its bundle's host, which went on listening on the script's
port (and, started without `AGENTTERM_LOCAL_ONLY`, on the Tailscale
address) after a run that had passed, and the next run failed inside its
first test. Now `test-both.sh`, `test-ios.sh` and `screenshots.sh`
(`scripts/lib/cleanup.sh`):

- check before they start anything that their ports are free (7795 and
  7796, 7798 and 7799, 7790 and 7791), and otherwise stop with the port and
  the path and pid of the program that holds it;
- start their Mac app with `AGENTTERM_LOCAL_ONLY=1`, as the Mac's tests do
  (#179): a host it starts listens on 127.0.0.1 only;
- stop the app first and wait for it to be gone, then the host;
- at their end stop, and name, every program still running whose file is
  inside the script's own folders, and every `agenttermd` that listens on
  the script's own ports, whoever started it. Nothing is matched by its
  name alone: an AgentTerm from `/Applications` or `dist/`, on its own
  port, cannot be one of them.

`test-mac.sh` does the same for its own tests with `left_behind` (#185).

Before a release all of them are run, in that order: the first is the
quickest to say that something is broken, the last needs everything else
to work.

What they need, once:

- For M and X: the terminal they are run from, or the app a coding agent
  runs in, allowed under System Settings > Privacy & Security >
  Accessibility. Without it the Mac tests are skipped, not failed: a run
  that says "Executed 0 tests" or lists them as skipped checked nothing.
- For P, L and X: Xcode with an iPhone simulator (an iPad one too, for the
  iPad), and `brew install xcodegen`. Name the simulator: the test resets its keychain, and
  `test-ios.sh` installs the app in it afresh for every run (#236: a Live
  Activity an earlier run left on had iOS launch the app before the test
  did), so it should not be the one an app you use is paired in. `scripts/test/test-ios.sh --list`
  shows the simulators.

One test, or a few:

```sh
swift test --filter OutputTrackerTests                    # a class
swift test --filter "ScreenMirrorTests|LoginItemTests"    # several
swift test --filter testAStringEndsWhereAnotherSequenceBegins
scripts/test/test-mac.sh RemoteMacTests                        # a class of the Mac app's
scripts/test/test-mac.sh "TabsTests/testClosing"                # tests whose name starts so
scripts/test/test-mac.sh "TabsTests/test(Closing|TheBar)"       # a pattern, as --filter takes
BEHIND=1 scripts/test/test-mac.sh                              # while someone works at this Mac: the app opens on its
                                                          # own display and never takes the keyboard; the tests that
                                                          # need it in front are skipped, to be run another time
BEHIND=1 scripts/test/test-both.sh "iPhone Air"                 # the same, for the two apps together
```

When a Mac test fails, its message ends with everything that was on screen
at that moment, element by element: most often that says what went wrong.
For a picture of the window as well:

```sh
SHOTS=/tmp/shots scripts/test/test-mac.sh RemoteMacTests               # of each test that fails
SHOTS=/tmp/shots ALL_SHOTS=1 scripts/test/test-mac.sh RemoteMacTests   # of every test, at its end
```

`ALL_SHOTS=1` is also the way to look at a change to the window without
opening the app: run a test that ends where the change shows, and look at
its picture. The iPhone scripts take `SHOTS` the same way.

### The figures

`scripts/test/measure.sh` (`CONFIGURATION=release` for the build users run)
takes the figures of `docs/PERFORMANCE.md` again: heavy cases made in a
folder of its own, each timed or weighed. Nothing fails on a figure;
compare with the table there after a change that may make AgentTerm
slower or larger.

### The pictures

The pictures of both apps, in the README, on the product page and in the
App Store, are taken the same way the apps are tested, by
`scripts/test/screenshots.sh`:

```sh
KEEP=/tmp/pictures scripts/test/screenshots.sh   # take them there, to look at first
scripts/test/screenshots.sh                      # put them where the pages take them from
ONLY=mac scripts/test/screenshots.sh             # only the Mac's one
ONLY=ios scripts/test/screenshots.sh             # only the iPhone app's: four on the iPhone, three on the iPad
ONLY=iphone scripts/test/screenshots.sh          # or ONLY=ipad: on one of them
ONLY=duo scripts/test/screenshots.sh             # three on the iPhone Duo, three on the watch paired with it
```

It builds the app into a folder of its own, starts a host with a demo
project, a second folder and stand-in agents (`scripts/test/demo-agent.py`,
which draws an agent's screen and reports usage without any account),
then runs `ScreenshotTests` of the Mac app and of the iPhone app, the
latter on the iPhone Air and on the iPad Pro 13-inch (`IPAD=` names
another), each paired by a link of its own. The iPad's go beside the
iPhone's in `fastlane/screenshots/en-US`, named `ipad-*.png` (#88). What a
picture shows is decided there: the demo project in the script, what the
agent says in `demo-agent.py`, where each picture is taken in the two
`ScreenshotTests`. They are taken again whenever a release changes what
they show, and looked at before they are committed. The iPhone's are
taken on the iPhone Air, whose screen is the size the App Store asks for.

The Simulator copies the Mac's pasteboard to the simulator's, and the
keyboard of iOS offers to paste what is there: a picture with the keyboard
up showed the text last copied on the Mac (#143). The script empties the
simulator's own pasteboard before the pictures are taken, and touches
neither the Mac's nor the Simulator's setting. What is copied on the Mac
while they are taken may still show: one more reason to look at each. They
are taken after the version was set (`make bump`), as the list of sessions
says the version and the protocol at its foot.

### Where a new test goes

| What is tested | Where | Start from |
|---|---|---|
| What the host answers, what a client is sent | `clients/Tests/AgentTermHostTests/Server/EndToEndTests.swift` | a test there that connects a client |
| What a client is sent on attach | `clients/Tests/AgentTermHostTests/Sessions/ScreenMirrorTests.swift` | `session(_:)` and `attach(to:)`, which give the session's own terminal and a client's to compare |
| The connection itself | `clients/Tests/AgentTermHostTests/Server/SlowLinkTests.swift` | a host on a port of its own and a real `AgentTermConnection` |
| What one host leaves for the next: a host that died | `clients/Tests/AgentTermHostTests/Server/HostDeathTests.swift` | `startHost()`, which runs the real `agenttermd` on the test's own state folder and port, and `kill` |
| The host as launchd runs it | `clients/Tests/AgentTermHostTests/Server/LaunchdHostTests.swift` | a launch agent of the test's own: a label no app uses (`com.example.agentterm-test.…`), its property list in the test's folder, never `~/Library/LaunchAgents`, loaded into the user's launchd and unloaded after |
| The Mac app | a class under `clients/mac/Tests/AgentTermMacUITests` | `MacUITestCase`: `app.press`, `app.write`, `app.menu`, `app.wait(for:)`, and `device()` for a second device |
| The Mac app on another Mac | `RemoteMacTests` | `startOtherMac()` and `pair()` |
| The iPhone app | `clients/ios/Tests/AgentTermUITests` | the test `scripts/test/test-ios.sh` runs |

A Mac test finds an element by what VoiceOver would say of it:
`.button("Pair Device")`, `.containing("could not read its settings")`,
`.id("mac-switcher")`. An element that
cannot be found that way has no name for VoiceOver either, which is worth
fixing in the app rather than working around in the test.

### A bug, before it is fixed

A bug that can be shown is shown first: a test that fails because of it,
run and seen to fail, then the fix, then the same test passing. The test
stays. What makes each kind of bug show:

- Something that depends on timing: make the slow thing slow. A link that carries little (`SlowProxy`,
  SES-9), output cut where the bug needs it cut (SES-16, SES-19).
- Something that fails on the other side: make it fail there. A host
  that is stopped (REMOTE-18) or killed (`killHost(on:)`, HOST-5, REMOTE-19), a port held
  by something else (HOST-7), a device that is removed (REMOTE-8).
- Something one device does to another: a second client on the same host
  (`device()`), which also remembers everything the host told it
  (REMOTE-16).
- Something slow: time it in the test and compare with itself, not with
  a number of seconds that holds on one machine only (SES-21).

## Cases

"The fixture project" is a plain folder with a file or two in it. "A second device" is another client on the same host.

### Sessions

| ID | Input | Action or event | Expected response | Checked by |
|---|---|---|---|---|
| SES-1 | A host with no session | A client creates a session with the command `echo hello-$((40+2)); exit 3` | The output `hello-42` arrives, then the exit status 3, then a session list without it | H |
| SES-2 | The app connected, the fixture project selected | Press the Shell launch button | A session starts in the project's folder and its terminal is shown | P, M |
| SES-3 | Stand-in agents `claude` and `codex` installed | Press the Claude Code launch button | A session titled "Claude Code" starts, runs the agent's program, and has a tab | M |
| SES-4 | Two sessions running, one with a line typed and not sent | Quit the Mac app and open it again | Both sessions are listed again, under the same ids, with what was typed still at the prompt | M |
| SES-5 | A session open on the iPhone | The connection drops and comes back | The app reconnects by itself and is back in that session | H (the host side), hand (the app) |
| SES-6 | A session started on one device | A second device attaches to it | The second device gets the same output; a session started on the Mac is listed on the iPhone, and one started on the iPhone on the Mac | H, M, X |
| SES-7 | A session that wrote 20,000 lines | A client attaches | The screen and the 10,000 newest lines above it arrive whole, in pieces, with no line lost or torn, ending where the session is now | H |
| SES-8 | A client that was attached and got N bytes | It attaches again naming how far it is | Only what the session wrote since is sent; a place that is not this session's gets all of it again, and is told so | H |
| SES-9 | A link that carries 100 KB a second; a link that carries nothing | A replay of 300 KB is sent; nothing is sent | The slow connection stays open and gets all of it; the silent one is closed as lost | H |
| SES-10 | A session in front on the Mac; a session open on the iPhone | Choose End Session | The app asks first, nothing ends before the answer, and after it the session is gone from every device | P, M |
| SES-25 | A session on the Mac and on the iPhone | End it from the × of its row or its tab on the Mac, from its row's menu on the iPhone | Each asks first, as End Session does | P (the row's menu); hand for the Mac's ×, which shows under the pointer only, and the Mac's UI tests never move it |
| SES-26 | A host given a home folder of its own, as a test's | A session is started in a folder that is not there; another with no folder | Both start in the host's home folder, not in the home folder of the person running the tests | H |
| SES-27 | A shell started with a command to type (`create`'s `typed`) | It starts; a second passes; Return is typed | The command is at its prompt and has not run; it runs once Return is typed | H |
| SES-28 (#160) | The Mac's terminal; a pasteboard of the test's own with two files | Quote paths; read the files; the terminal's view | A plain path as it is, one with spaces or a quote quoted for the shell; both files read; the view registered for files dropped | U |
| SES-29 (#189) | The Mac and the iPhone connected | The Mac creates a shell with a request number while the iPhone creates one without; the Mac attaches to the iPhone's; the Mac starts a shell whose program cannot run, with its number | The Mac's `attached` carries its number, the iPhone's none, the attach none, and the iPhone is never given the Mac's; the refusal is an `error` with the number of the launch it refuses, to the Mac alone. Before the host gave it back: seen failing, then passing | H |
| SES-11 | A client that is not attached to a session | It sends input for that session | The input does not reach the program | H |
| SES-12 | Text written for a session and not sent | Leave the terminal, or close the app, and come back | iPhone: the text is in the message field again. Mac: it is still at the program's prompt | P; M as far as the host goes: the session is there and replays what was typed. What the Mac's terminal draws cannot be read through accessibility |
| SES-13 | A replay holding a question the program once asked its terminal | The replay is fed slowly, longer than five seconds in all | The emulator's answer does not reach the program; a question asked after the replay is answered | H |
| SES-14 | A full screen program on the other screen, with the cursor hidden, the mouse and pastes reported | A client attaches | Its emulator shows the same screen, cursor and modes without the program drawing again; when the program ends both are back at the shell's screen | H |
| SES-15 | Output drawn for 80 columns, then a session resized to 40 | A client attaches | The lines are laid out for 40 columns, as in the session's own terminal | H |
| SES-16 | Output that stops in the middle of a color sequence, a character of three bytes, or a title | A client attaches at that moment, and the rest is written | The client shows what the session's own terminal shows: nothing of the sequence appears as text | H |
| SES-17 | A program that asked where the cursor is and which terminal this is | A client attaches | Nothing in what it is sent makes its emulator answer | H |
| SES-18 | An emulator that already holds other text and is on the other screen | It is sent a session's screen | It is left as the session is, with nothing of before | H |
| SES-19 | A title that never ends: its program was killed, or the output is binary; then colored text | A client attaches, also right after the escape that cut the title short | The client shows what the session's own terminal shows, once, in its colors | H |
| SES-20 | An image of 1.5 MB being written, more than is kept of one sequence | A client attaches in the middle of it, and the rest is written | The client is sent a few kilobytes, misses the image and draws none of it as text; what follows the image shows | H |
| SES-21 | A session with 10,000 lines that says nothing meanwhile | Ten clients attach one after the other | The screen is written out once: the ten take less time together than the first did. After more output it is written out anew. Writing out 10,040 lines takes less than eight times as long as writing out 2,640: in proportion to the lines, not more | H |
| SES-22 | A client that is still connecting | It is asked to send something | That waits and follows the greeting; the host answers it instead of closing a client whose first word was not its hello | H |
| SES-23 | A session whose program waits | Its program is killed (SIGKILL) | Every client is told that the program of that session stopped unexpectedly, that it was killed, and that its session ended; it is not started again | H |
| SES-24 | A session whose program ignores the hang-up; another that waits | The first is closed from a device (SIGHUP, then SIGKILL); the second is stopped by Control C (SIGINT) | Nothing is reported | H |
| SES-30 (#293) | A session's screen being replayed (attached, connected again, earlier lines loaded on the iPhone) | The user types `ls` and Return, pastes, or drops a file | It reaches the program; only the emulator's answers to what the replay asks are held back (`TerminalController.isReplaying`). Before the fix everything sent during the replay was dropped, and nothing said so. `ReviewTerminalTests` | U |
| SES-31 (#275) | A shell that ended, and another started after it, given the same number for its terminal | Something is still written to the first (a delayed step of an answer, typed input), or the program in front of it is asked | Nothing reaches the second shell, and no program is said to be in front of the first: its terminal is closed after every write asked before, and written to no more. Before the fix the bytes were typed into the next shell every time, and `foregroundCommand` named its program. `ReviewCorePTYTests` | H |
| SES-32 | Random output: long lines gone back to and changed, Vietnamese, wide characters, emoji of several characters, margins, a full screen program entered and left, sizes; and a full screen program in the middle of a sequence over 300 lines | A client attaches | What it draws is the host's own screen, row for row; the lines behind the full screen program are there when it leaves. The library alone left rows out where a wrapped line had been changed: about a quarter of the runs differed | H |
| SES-33 | A session of 12,000 lines; ten of them, with another session started meanwhile; one resized between 20 and 200 columns while it writes | Their lines are packed; it writes on | They take less than a third of the memory, as the system counts it too, and are the same lines; as many are kept as promised at every width. Before the pages were kept out of the fork the ten took 70 MB packed instead of 4: seen failing | H |
| SES-34 | A program that wrote a link (OSC 8) | A client attaches | The link is there to open, and what is written after it is none | H |

### Session names and usage

| ID | Input | Action or event | Expected response | Checked by |
|---|---|---|---|---|
| NAME-1 | An agent's session whose agent saved a conversation | The host looks at the sessions | The session is named after the conversation's title | H |
| NAME-2 | Two sessions of one agent in one folder | Each has its own conversation | Each session gets its own conversation, not the other's | H |
| NAME-3 | A session started on the Mac | Look at the folder list, the tabs, and the iPhone | The same name and icon in all three | M (Mac), X (name on the iPhone) |
| USE-1 | What each agent's service answers about limits | The host reads it | The limits are listed as the agent's own usage screen lists them | H |
| USE-2 | A sign-in for one service; one that has run out | The host asks for usage | The sign-in goes only to the service that issued it; one that ran out is not sent and never renewed | H |
| USE-3 | An agent's session in front | Look under the terminal, press the band | The band shows model, context and limits; pressing it opens the details | hand (the band is there in M; its figures need a real account) |
| USE-4 | A user with a status line of their own | Claude Code runs AgentTerm's status line | The user's own still runs, with the same input | H |
| USE-5 | A Claude Code session whose usage the status line relay cannot save | The relay runs; it saves again; then it cannot again | The relay leaves why next to the file and removes it once it saves. The host reports it once for the session, with the relay's words, and again after it was saved in between | H |

### Numbers out of range

| ID | Input | Action or event | Expected response | Checked by |
|---|---|---|---|---|
| SYS-5 (#296) | A figure out of what a whole number holds from the host: a percentage of a limit, the time a limit starts over, a length of time, a run's date (1e300) | Shown | In words, the nearest whole number (`Int(saturating:)`), never a stop of the app. Before the fix each stopped the app that showed it. `ReviewMessageTests`, `ReviewTerminalTests` | U |

### Terminal size

| ID | Input | Action or event | Expected response | Checked by |
|---|---|---|---|---|
| SIZE-1 | Two clients attached with different sizes | One takes control; the other only watches | The PTY has the size of the one that took control; watching changes nothing | H |
| SIZE-2 | A client attached that is not the driver | Its emulator answers a question by itself | The session is not taken away from the driver | H |
| SIZE-3 | A session open on the iPhone | The Mac takes the session at a larger size | The iPhone shows the Mac's terminal scaled down with "Fit This Screen", which takes it back | P (`TAKEOVER=1`) |
| SIZE-4 | A session started on the Mac | A second device takes control at 40 × 20 | The Mac says another device is using it, names 40 × 20, and offers "Use This Window's Size"; pressing it gives the Mac's size back | M |
| SIZE-5 | A session at the size that fits | Make the text four steps larger, then back to the actual size | Fewer columns while it is larger; the same number again afterwards | P, M |
| SIZE-6 | A session open on the iPhone | Turn the phone on its side, bring up the keyboard | The terminal keeps a usable height; one row holds back, the keys, the message field and the menu | L |
| SIZE-7 | The Mac's launch screen | Start a shell | It starts at the size its pane shows it at, not one it is made smaller to afterwards | M |
| SIZE-21 (#370) | A display of one pixel a point and one of two | The grid of an area worked out before a terminal is there | The one the terminal then has, on each. `testTheGridWorkedOutBeforehandIsTheViews` | U |
| SIZE-8 | A session the Mac and the iPhone show, the iPhone using it | The iPhone goes; the Mac's window is resized; the Mac app is used; the Mac types in it | The session stays at the iPhone's size and nobody drives until the Mac types, then it takes the Mac's; an iPhone coming back takes its own at once, without a button | H |
| SIZE-9 | A session started on the Mac, in a pane smaller than an iPad's grid | A second device takes control at 300 × 100 | The Mac shows the whole grid, scaled down to fit its pane, as the iPhone shows the Mac's: the last rows, where the prompt is, are not cut off; taken back, it fills the pane again | M |
| SIZE-12 (#167) | A phone takes a shell at 45×120: narrower than the pane, taller | The Mac shows it | In the middle, scaled down to fit, the first row and the last in sight | M |
| SIZE-13 (#167) | A phone takes a shell at 45×20, then grows it to 45×120 | The Mac shows it | Laid out again for the new grid, whole | M |
| REMOTE-23 (#167) | Another Mac on show; a phone takes one of its shells at 45×120 | This Mac shows it | As SIZE-12 | M |
| SIZE-14 (#167) | A shell below an agent, its part lower than 35 rows; a phone takes it at 45×35, as the owner saw it | The Mac shows it | In the middle of its part, whole: none of it cut off | M |
| SIZE-15 | The iPhone, with more lines than fit | The room for the terminal gets a little lower, less than a row; the session is taken back from a Mac with a larger grid | The last row is whole and in sight, at once and not only when something is written; whoever reads further up stays there. Before, up to a row was cut off in the first case and some twenty in the second. `PhoneTerminalViewTests` | T |
| SIZE-16 | The iPhone, with a full screen program that draws its last rows by their place, as Claude Code does | A bar over the terminal ("Reconnecting…") comes and goes while the program writes; the room stays smaller | No row is lost and none is drawn over another: the terminal keeps the session's size, and takes the new one once the host says so, with the modes the program set. Before, "auto mode on" was drawn over the line under the prompt. `PhoneTerminalViewTests` | P (`scripts/test/test-phone-terminal.sh`) |
| SIZE-17 | A session an iPhone uses, as tall as its pane on the Mac, and one larger than it | The Mac shows it | The frame around it stays off the pane's edges, the usage band under it too. `FramedGridTests` | U |
| SIZE-18 | A session of more rows than its pane on the Mac, its prompt in the first | The Mac app opens, and lays the terminal out while the session's lines are on their way | They are drawn at the size they were made for, the prompt with them; then the terminal takes the pane's size. Before, the lines pushed the prompt out of the screen: seen failing, then passing. `ReplayTests` | U |
| SIZE-19 | A session another device has at 80×24, the size taken for the Mac's own until it is laid out | The Mac app opens | It is shown in its frame as at any other size, "In use on" over it. Before, it filled the pane: seen failing, then passing. `ReplayTests` | U |
| SIZE-20 | Sessions another device uses, in the parts of a split, one of them scaled down to fit | The Mac app opens on them | Each is within its frame, scaled. Before, one laid out before it was in the window lost its scale, and its text was over the frame | hand: looked at in pictures of the window |
| REMOTE-24 (#167) | Another Mac on show; a phone takes a shell below an agent at 45×35 | This Mac shows it | As SIZE-14 | M |
| SIZE-10 (#120) | A session of the Mac's own app, then used on a device named "Manh's iPad"; on the Mac, a phone named iPhone using one | The device watches; then takes it | The device is told the Mac has it, by the Mac's name; then the Mac is told the device has it, by the device's name; the one that has it is not named to itself. The Mac's banner reads "In use on iPhone · 40×20"; the iPhone's names the Mac by its name, not "another device" | H, M, X |
| SIZE-11 (#157) | The Mac's app and an iPad that says it is one, attached to a session | The iPad takes it, then the Mac | Each is told the other with what it is (`kind`); an iPad's icon for the iPad, none for the Mac | H |

### Quick launch

| ID | Input | Action or event | Expected response | Checked by |
|---|---|---|---|---|
| LAUNCH-1 | Two of the four agents installed | Open the app | In the header, launch buttons for those two and for Shell, and the other two dimmed, said to be not installed (#50); the host tells which are installed | H, M |
| LAUNCH-6 | The Mac app, Antigravity not installed | Its button in the header; Look Again; Install in a New Shell | A sheet with its maker's command and page; still not found, and why that may be; a shell with the command typed at its prompt, not run (the test ends it without pressing Return) | M |
| LAUNCH-8 (#202) | The Mac app not connected to its host: the app's port held by something that is not a host, as HOST-7 | File > New Shell | Nothing is started; the window's notice says at once `StateWords.notStarted` (why, and to start it again once connected), and OK closes it. Before the fix nothing happened and nothing was said beyond the window's "could not be started". The same check stands before every way of starting a session (New <agent>, the menu bar's, a part of the split turned on with no tab free); the part cannot be pressed while not connected, since the window then shows why in place of the tabs, so no test turns it on | M |
| LAUNCH-7 | Each of the four agents, and one AgentTerm does not know | Its guide | Its maker's macOS command as read on the maker's page on 2026-11-15, another way where there is one, an https page; none for the unknown one; the words of the title, the message and the help | U |
| LAUNCH-9 (#223) | The Mac app, the four agents installed, an empty folder, the window at its smallest | Look at the buttons in the middle: Claude Code, Codex, Antigravity, Copilot CLI, Shell | Each keeps its label whole on one line, as wide as in a wide window and as tall as the shortest, inside the window and over no other, each row centred. Before the fix they were squeezed into one row and their labels broke inside words ("Antigra/vity"). The iPhone's launch buttons are one line each by their own rule (a label is made smaller, down to three quarters, before it is cut), looked at by hand with the four agents. `LaunchButtonsTests.testTheLaunchButtonsOfAnEmptyFolderKeepTheirLabelsOnOneLine` | M; the iPhone by hand |

### The Mac window and its tabs

| ID | Input | Action or event | Expected response | Checked by |
|---|---|---|---|---|
| WIN-1 | A host with one folder | A second device adds a folder, then removes it | The Mac's list gains the folder, then loses it | H, P, M |
| WIN-2 | A session started in a folder that is not listed | Look at the list | The session is under "Other" | P, M |
| WIN-3 | The window with its sidebar | Press Sessions in the bar of places twice | The sidebar goes and comes back | M |
| WIN-4 | The window on Sessions, with a session | Press Settings, then Sessions | Settings lists its panes at the left and shows General in the middle, the terminal hidden; back on Sessions the folders and the session's terminal are there again | M |
| WIN-5 | The window on Settings | Start a shell or an agent from the header | It is shown in Sessions | M |
| WIN-6 | The app staying in the menu bar (on by default), its window closed (#182) | Open the app again, from the Dock, Launchpad or the Finder | Its window is shown, in front | M |
| WIN-7 (#372) | A window with no session, then with two terminals beside each other | Look for SwiftUI views in it; open Settings; leave them | None before; some while Settings is shown; none after | M |
| WIN-8 (#372) | The window made as small as it goes | Look at its size | 940 by 592 points, the header with it, as in 0.16.0 | M (with LAUNCH-9) |
| WIN-9 (#372) | The pictures of `ALL_SHOTS=1`, taken on one display of 0.16.0 and of the build | Lay one over the other | The same but for what a test names or times differently; the words of the header, of an agent's notice and of the install sheet are whole where 0.16.0 cut them | hand |
| TAB-1 | A shell and two agents | Pick the shell in the sidebar | Each of the three has a tab, at one level, and the shell's terminal is shown | M |
| TAB-2 | The same | Pin an agent's tab | The host has the pin | H, M |
| TAB-3 | The arrangement from TAB-2 | Quit the Mac app and open it again; look on a second device | The same arrangement on both, also after the restart | H, M |
| TAB-4 | Several tabs, agents at work among them, a shell's pinned | Close Others, Close All | The app asks before ending a session at work (TABS-7); the pinned tab stays | M (Close Others: it asks, and the pinned tab stays) |
| TAB-6 (#127) | An agent's session on the iPhone | Pin it from its row's menu | Its row says it is pinned; the host is not told (the pins are the iPhone's own since 2.0) | P |
| TAB-7 (#169) | A tab or a session with its × | The pointer is over it; a click beside the glyph, within the control | An 18-point control with a background closes it; a click outside it selects | hand: the tests press elements through accessibility, which does not show where a click lands |
| TABS-1 | Agents and shells on a computer, arranged in the Mac's strip | Look at the computer's list on the iPhone | All of them at one level, whatever each is: at first in the order of the tabs, then in the iPhone's own (HOME-3); one the arrangement has not heard of last. `SessionArrangementTests` | U, P |
| TABS-2 | Ending a session | What is asked, in `CloseWords` | "End Fix login?", "The program running in it is stopped." | U |
| TABS-3 | Two shells, one running `sleep 600` | End Session on that one's tab; Cancel; again, End Session; then the other's | It is asked, and runs on; then it ends alone, its tab gone; the other, at its prompt, ends with nothing asked | M |
| TABS-7 | A shell at its prompt, a shell running a command, a session started with a command, an agent working, waiting or done | Close each from the list at the left or the strip: its ×, its menu, Close Others, Close All, ⌘W | Asked first only for a command running or an agent not done (one whose state is not known counts as at work); a shell at its prompt and a done agent close at once; a menu item has "…" only when it will ask | U, H, M |
| TABS-6 (#152) | A shell, picked | Pick the folder in the list; the shell | The folder's row alone is marked, the shell still shown; then the shell alone | M |

### Panes (#69)

| ID | Input | Action or event | Expected response | Checked by |
|---|---|---|---|---|
| PANE-1 | Three tabs in one pane | Move one to a new pane on the right, then show it in the first pane again | It is in one pane at a time; the pane it left closes, its tab gone | U |
| PANE-2 | Two panes | A new tab comes; a tab is shown | The new one goes into the pane the keyboard is in; showing a tab moves the keyboard to its pane | U |
| PANE-3 | Three panes, the middle one with tabs | Close it; close panes until one is left | Its tabs join the pane nearest to it, which takes the keyboard; the last pane stays; nothing ends | U, M |
| PANE-4 | A pane whose front tab ends | The tab goes | The tab before it comes to the front | U |
| PANE-5 | [ a \| [ b / c ] ] | Move the keyboard left, right, up and down | To the pane on that side, none past the window's edge | U |
| PANE-6 | Two panes | Show one alone; another takes the keyboard; close the one shown alone | Only it is shown, then all of them again | U |
| PANE-7 | A layout of two panes | It is kept as JSON and read back; a pane is split after | The same layout; the new pane has a name of its own | U |
| PANE-8 | Four tabs, two of them in a pane, moved | Look at the pane's strip | Its own two, in the arrangement's order | U |
| PANE-9 | Two shells | Look at the strip, the pane's and a tab's actions, the menu bar | Both are tabs of the one strip; no button, action or menu item gives the project a second strip, starts a tab from the strip, or moves a tab to another pane | M |
| PANE-11 | Two projects, a shell in each | Pick each folder in turn; pick a session of the other project in the list | Each shows its own panes and none of the other's tabs; the session shows its project | M |
| PANE-12 | An agent; below turned on, which starts a shell | Look at the strip and the list; turn below off; end the agent | Both are tabs at one level, and rows of the list with the same inset; both on show; off, the shell runs on, its tab in the strip; the agent ends alone, and the shell is shown | M |
| PANE-14 | An agent the user types to | A shell is started in its folder from another device | The keyboard stays where it was | hand |
| PANE-15 | An agent and its shell below it, Vietnamese input (Telex) | Type in one, click into the other, type | Each composes in its own terminal | hand |
| PANE-16 | Two shells | Pick each tab; pick each session in the list; Tab > Next Tab twice, then Previous Tab | The keyboard goes to the terminal picked, each time, one shown at a time | M |
| SPLIT-1 | Two shells | The right turned on; below turned on; the first's tab picked; its menu's Show on the Right; the right turned off | The right shows the second, with the keyboard; below a new shell, with the keyboard, all three on show; the keyboard back on the left, nothing moved; the first on the right with the keyboard, the second on the left; the first gone from view, still running and in the strip. A tab dragged onto a part: by hand, the tests do not move the pointer | M |
| SPLIT-2 (#188) | Two tabs, the first on the left, the right off; the same with nothing picked; three with the left's on the right and below on; one below moved to a right that is off; the left's session ended, the other two on the right and below | Its menu's Show on the Right (or Show Below); the session ends | The first on the right alone, with the keyboard, the second on the left: no tab in two parts; parts already on change places; the part a tab left from the right or below is turned off; the right's tab moves to the left | U (`TabSplitTests`), M (the first, and below's moved to a right that is off; a picture after each) |
| SPLIT-3 (#188) | One tab, on the left; or two, the other on the right | Show on the Right (or Show Below) on the left's | Refused, nothing moved, no shell started; the window's notice says `TabSplitWords.leftKeepsIt` at once | U, M (the first; a picture of the notice) |
| SPLIT-4 (#189) | One shell, the host's answers held back (`SlowProxy.hold`) | The right turned on, then below, then the answers let through | The right shows the first new shell, below the second, all three on show | U, M |
| SPLIT-5 (#189) | Two shells, the second on the right; the host's answers held back | Below turned on; the right turned off; the second's tab picked; the answers let through; or the part turned off, or the host's error | The second on the left, below still off; then below shows the new shell. Turned off, or after an error or a lost connection, the part waits no more. Both tests check that the app has not heard of the new shell while held | U, M |
| SPLIT-6 (#189) | A part waiting for the shell launched for it | A session launched for no part comes into the strip; then the host names the part's own (`attached`'s `request`) | The other is not taken, the part still waits; then it shows its own | U (`TabSplitTests`) |
| SPLIT-7 (#189) | The right and below both waiting, each for its own launch | The host refuses below's launch (`error`'s `request`); an error for a request no part made | Below waits no more; the right still waits and takes its own shell | U (`TabSplitTests`) |
| SPLIT-8 (#188) | Three tabs, the first on the left, another on the right | Pick the left's, the right's, the one not shown; Next Tab; View > Keyboard to the Right, to the Left | None is moved between parts: one shown in a part takes the keyboard there; one not shown takes the place of the tab in the part with the keyboard; no tab is in two parts, and none is started | U, M |
| SPLIT-9 | A tab on the left, the right or below | Its part is turned off; its session ends | Off, the left has the keyboard and the session runs on; ended, its part closes, and the left takes the tab before it in the strip | U |
| SPLIT-10 | A window split, a part waiting | The app quits and opens again | The same tabs in the same parts, with the shares and the keyboard's part; nothing waits | U |
| PANE-18 | Tabs, a shell below an agent | Click a tab, its close button, a session in the list, the agent's terminal while the shell has the keyboard | Each click does what it says at once, and the keyboard goes where it was clicked | hand: the mouse's own events cannot be given to the app without moving the user's pointer |

### Long sessions and the agents' own records

| ID | Input | Action or event | Expected response | Checked by |
|---|---|---|---|---|
| HIST-6 | A session of 3,000 lines opened again on the iPhone | Scroll to the top, twice | It came with 500 lines above the screen; each time earlier lines load, 1,000 more, a strip saying so, and the line in view stays in view; the host writes out only as many as asked and says how many it keeps. One swipe loads one page, and not before the finger is lifted (#383): a swipe stopped at the top asked once more as its page was drawn, and one brought two or three pages; and under a finger still down the page that came moved the view hundreds of lines up. The first page is loaded by a slow drag, the second by a fast swipe, and the first line in sight is read off the picture. `PAGES=only scripts/test/test-ios.sh` | H, P |
| HIST-6b (#235) | A device's terminal with lines above to be asked for; a program that draws on the other screen in place many times a second, as Claude Code does while subagents work; then the main screen again | It draws; earlier lines are asked for on each screen | On the other screen, which has no lines above it and so always reads as at its top, nothing is asked for; on the main screen they are, as HIST-6. Before the fix the iPhone asked for 1,000 more lines while the program drew, and the host's replay of the screen landed over what was being drawn, which put the part showing the subagents wrong until the session was opened again. `LiveOutputTests`; and `LiveScreenTests`, which ruled out output cut anywhere (inside a character or a sequence) and attaching in the middle as causes | H |
| HIST-27 | Antigravity's SQLite store, `conversation_summaries.db`, made with the schema 1.5.12 gave it and rows made up, and no `conversation_metadata.json`; then the earlier list beside it; a store that is not a database, one without the table, one whose table lacks columns; a store an Antigravity holds open and writes to; a transcript beside it | Listed; listed with both; listed, and asked why not; listed while it is written, and after it is closed | Its conversations, newest first, by title or else preview, with the folder, the time and the transcript's file, another folder's and an empty one left out; once each, as the store says, one only the earlier list has still there; only the earlier list's, the reason said ("It is not a database that can be read", "It has no table…", "Its table … has no …") and every file as it was; what the store holds, not yet what is only in its write-ahead log, no file made beside it and Antigravity's checkpoint not held back (#224). Sessions are named, and their usage found, by it. `AgentHistoryTests` | H |
| HIST-28 | A conversation of Claude Code, one of Codex, and Codex's list of prompts, listed once | Listed again when none can be read any longer; then when one title and one prompt changed | The same titles: a file that did not change is not read again; the changed ones are read. `AgentHistoryTests.testAFileThatDidNotChangeIsNotReadAgain` | U |
| PERF-1 (#201) | A message of 1,000 bytes; one larger than a frame may be | Sent | The small one in one frame; the large one in pieces of no more than 256 KB, joined whole | H |
| PERF-2 (#201) | A folder of 25,000 entries with long names, whose list is larger than a message could hold | Listed by a client | It arrives whole, in pieces | H |
| PERF-6 | A terminal of 5,000 lines on the iPhone | A fast swipe, five times (`SCROLL=only scripts/test/test-ios.sh`) | The app's processor work while it coasts is measured; the figures are in PERFORMANCE.md | P |
| PERF-7 | A session of 10,000 lines | A client attaches; another asks something meanwhile; the session writes meanwhile | The other is answered at once (measured: `scripts/test/measure.sh`); what was written follows the screen | H |
| PERF-8 | The real host, on a state folder of its own | Twenty sessions opened and ended, then 180 more (`scripts/test/measure.sh`) | `leaks` finds nothing; what it has allocated (`heap`) after 200 is within 15% of what it was after the first 20 | H |
| PERF-9 | The iPhone app, two agents' sessions listed (a shell's menu has no Pin since #127) | A session's menu opened and an entry picked, each step timed, as XCUITest does them and with its wait for the app to be idle left out (`IDLE=only scripts/test/test-ios.sh`) | The figures: 61 s for the press and 61 s for the pick while the menu is open, 1.5 s and 0.4 s without the wait; a tap with no menu about takes 2 s either way (measured 2026-11-14, #65) | P |
| PERF-13 | The iPhone app's New Session sheet, two listed folders; then the same at the end of the whole test, after the second computer | "Move Down" chosen in the first folder's menu again and again, the order looked at each time (`MENU=only` or `MENU=after scripts/test/test-ios.sh`, `MENU_ROUNDS` times) | How many touches were lost. 0 of 30 alone and 0 of 20 at the end of the whole test, each round 3.1 to 3.3 s (measured 2026-11-15, #83). The two losses of ten runs made with the repeated gestures taken out were not seen again | P |
| PERF-10 | The Mac app, told to note when its main thread is held up; a session writing 12,000 lines | At rest, then while it writes, the app left alone meanwhile (`MEASURE=1 scripts/test/test-mac.sh MainThreadMeasurements`) | The figures: how often its main thread took longer than 16 ms to answer, and the longest; in PERFORMANCE.md. Skipped unless asked for | M |
| PERF-14 | The Mac app and its host, with no session; ten sessions of 20,000 lines, one on show; each looked at in turn; one writing 500 lines a second, out of sight and on show | Left alone meanwhile (`MEASURE=1 RELEASE_APP=1 scripts/test/test-mac.sh testWhatTheAppWeighs`) | The figures: the memory and the share of a processor core of each; in PERFORMANCE.md. Skipped unless asked for | M |
| PERF-15 | A session of 2,000 lines that was never looked at; a terminal given 3,000; a short one | It is looked at; it goes out of sight and writes on; a setting changes how far terminals scroll | Out of sight only the last 500 lines are kept, whatever the setting; looked at, or on show when the app opens, all of them are there, asked of the host only when some may be missing, and not again when going back and forth | U, M |
| PERF-16 | The Mac app and its host, release builds; a file of 100,000 lines | One empty session on show, then more out of sight; 10,000 lines on show; `cat` of the file; 200 tabs opened and closed; the file with all its lines kept (`AGENTTERM_FLOOD_FILE=<file> MEASURE=1 RELEASE_APP=1 scripts/test/test-mac.sh testTheFiguresToMeet`, `testWhatLongSessionsAndClosedTabsLeave`) | The figures: memory, wake-ups a second at rest, and how long `cat` takes; in PERFORMANCE.md. Skipped unless asked for | M |
| PERF-17 | The Mac app, told to note when it draws, on a host with a session | Opened seven times; then the app presses 300 keys of its own in the terminal, nothing going through the Mac's keyboard (`MEASURE=1 RELEASE_APP=1 scripts/test/test-mac.sh testHowSoonAKey`) | The figures: from the start of the process to the terminal drawn in a window on screen; from a key to the picture with its echo handed to macOS, and the app's share. In PERFORMANCE.md. Skipped unless asked for | M |
| PERF-18 | The last output of a session, given in pieces of many sizes | Its end asked for, short of the limit and past it | It is the end of what was written, byte for byte, and no fewer than the limit are kept. `RecentOutputTests` | U |
| PERF-19 | A terminal on the Mac with a few short lines; one with many, scrolled | It is drawn; a line is written, taken away; it is scrolled by rows and by part of one | Only what is written has a picture, no wider than it needs; only the strip that changed is drawn again; scrolled, the strips drawn already are moved, and the picture is the one drawn from nothing. `MacTerminalViewTests` | U |
| PERF-20 | An app whose main thread is busy while the host answers it | It takes what came (`deliverWaiting`), and then its main queue has its turn | All that came is there, in its order, and none of it twice. `SlowLinkTests` | H |
| PERF-21 | The Mac app, three sessions that draw as an agent does, their titles turning ten times a second | Looked at in turn for 70 seconds (`MEASURE=1 RELEASE_APP=1 scripts/test/test-mac.sh testWhatTheAppHoldsWhileAgentsWork`) | What the app holds is measured every 10 seconds and does not follow how long; the figures are in PERFORMANCE.md | P |
| PERF-22 | 400 conversations of an agent, listed once | Listed again, none changed (`scripts/test/measure.sh`) | Measured; the figures are in PERFORMANCE.md | P |
| PERF-23 | An app connected to its host | The connection is closed, and let go of | It is freed, with the messages it brought last (#374). `ConnectionLeakTests` | H |
| PERF-24 | The Mac app, which lost its host once; another, paired with a second computer | An agent's notice, its tab, a split, Settings, the pairing sheet and the window itself opened and closed, 3 rounds and then 6 more; in the other every other sheet (a computer's folders, pairing with a computer, installing an agent, the onboarding) | None of the app's own kinds of object grows with each round, nor what CoreImage keeps of a drawn code (`heap`), and none is leaked (`leaks`). `LeakTests`; with `AGENTTERM_HEAP_DIR` the app's memory is written there, to compare | M |
| PERF-25 | The iPhone app, connected to two computers | A terminal opened, left, opened again and its session ended, a folder looked for, Settings' screens and a computer's opened, the list filtered, 2 rounds and then 5 more (`LEAK=only scripts/test/test-ios.sh`) | None of the app's own kinds of object grows with each round (`heap`), and none is leaked (`leaks`); what iOS itself keeps is named in `scripts/test/compare-heaps.py`. A terminal that was left is closed (#376): `testATerminalThatWasLeftIsClosed` (T). A notification's buttons go with it, an answer not sent with its session: `WhatIsKeptOfQuestionsTests` (T) | P, T |

### Keeping the Mac awake, starting at login

| ID | Input | Action or event | Expected response | Checked by |
|---|---|---|---|---|
| AWAKE-1 | Keep awake on | A session starts; the last session ends | The hold on sleep is taken, then let go | H |
| AWAKE-2 | Keep awake off on a Mac and on a second Mac that shows it | Switch it on on the one; switch it off, or an option on, on the other | Each shows what the other set. The iPhone has no such switch since 2.0 | H, M |
| AWAKE-3 | Keep awake on with "after 1 hour" | The hour passes | The switch goes off on both devices | H |
| AWAKE-4 | Keep awake on, a session running, macOS refusing the hold | Refreshes go by; then macOS gives the hold | It is reported once, that the Mac could not be kept awake; once held, the report says it is kept awake again | H |
| AWAKE-5 | Keep awake on with "only while an agent is working", a shell and an agent | The agent works, waits for permission, works, is done; then the option is turned off | Held while it works, let go while it waits and when it is done; the shell holds nothing. Off, the sessions hold the Mac awake as before. Options saved before the option existed read with it off | H |
| LOGIN-1 | A host that can be started at login | A client switches Start at Login on, then off | A launch agent naming this host's program is written, then removed; every client is told | H |
| LOGIN-2 | A host with a state folder of its own | Connect | No client shows the switch | H |
| LOGIN-3 | Start at Login on | Log out and in again | The host is running without the app having been opened | hand |
| LOGIN-4 | Start at Login on, and the app moved since: the launch agent names its host where it was | The app's host starts from where the app is now | The launch agent names this host's program | H |
| LOGIN-5 | Start at Login on for the installed app | A build that is not part of an app starts its host, or the installed host is started by hand with other arguments | The launch agent is left as it was | H |
| LOGIN-6 | A host launchd started from its launch agent, the app closed | The host is killed (SIGKILL); then it is stopped as asked (SIGTERM) | launchd starts it again after the kill, and says it was killed; after the stop it does not | H |
| LOGIN-7 | Start at Login on | The app starts its host; again while it runs; the host is killed within ten seconds of its start and the app starts it; Start at Login is turned off, the host stopped, and the app starts it | launchd starts it, once; started again at once, not after launchd's ten seconds, and the app is told it was killed; with the switch off the app starts its own and launchd has no job left | H |
| LOGIN-8 | A launch agent written by 0.5.0, without `KeepAlive` | The host it names starts; the same host started by hand with other arguments | It is written again as this version writes it; by the other, it is left as it was | H |
| LOGIN-9 | A host that can be started at login, run for the first time | It starts; the user turns Start at Login off; the next host starts | It is on by default; then it stays off: the user's choice is kept | H |
| LOGIN-10 | A host that can be started at login, where its launch agent cannot be written | It starts; then the next host starts, with the launch agent's folder writable | Start at Login stays off; then it is turned on: the failure was not taken for the user's choice | H |

### Menu bar, permissions, the host

| ID | Input | Action or event | Expected response | Checked by |
|---|---|---|---|---|
| MENU-1 | The window open | Close it | The menu bar icon stays, and its menu opens the window again | hand |
| MENU-3 | The Mac app on its host, a session running; then with another Mac on screen | Restart Host… in the menu bar icon's menu | The window comes and asks, with how many sessions end; Cancel leaves all as it is, Restart Host ends them and the app connects to a new host. With another Mac on screen the item is dimmed | hand |
| MENU-2 | The app running | Choose File > New Shell, New Claude Code | A session of each kind starts | M |
| PERM-1 | The app running | Open Settings > Permissions | Each permission is listed with whether it is allowed, Notifications among them (#180), and Files & Folders since macOS 27.3 | M |
| PERM-2 | macOS 27.3, AgentTerm let to control one app only, then every app | Open Settings > Permissions | System & App Protection Override says "Some apps", then "Allowed"; Settings opens its pane | hand |
| HOST-1 | A host from another copy of the app on the app's port | Open the app | A banner names the other host's path and offers this app's own | M |
| HOST-13 (#204) | A program that is not an AgentTerm host (the test runner, through a `SlowProxy` in front of the host) on the app's port | Open the app | The banner says the port is in use by that program, by its name (`PortWords.inUse`); it is not called another copy's host, and neither Use This App's Host… nor Restart Host… is offered. Before the fix the banner of another copy's host named `xctest` | M |
| HOST-2 | A host of another protocol version | Connect | Both apps say the versions differ | H, P |
| HOST-14 (#214) | A host of protocol 32 (`protocolVersion`), which refuses what came after it as the real one does; then one of this release | A client connects and sends `deviceInBackground`, then asks for the agents | The earlier host is not sent it and answers no "malformed message"; the host of this release is sent it. Before the fix the earlier host answered "malformed message", which the Mac app showed as a notice on its first opening after an update. `EarlierHostTests`. On the Mac, `HostReleaseTests.testAHostOfAnEarlierProtocolIsSaidInTheBannerOnly`: the banner says the host is from an older version, the app is connected, no notice says it a second time, and Restart Host… takes the banner away. That a notice already there goes once a host of the app's own release answers is not reached by a test | H, M |
| HOST-15 (#271) | A signed-in client that sends a count out of range: `attach` with `have` of `Int.min`, other counts below zero | The host answers | It goes on: the count is taken as none. Before the fix each stopped the host and every session with it. `ReviewCoreTrapTests` | H |
| HOST-16 (#273) | `devices.json` or `settings.json` the host cannot read (a field of a later build, a file cut short) | The host starts | The file is put aside as `<name>.unreadable`, the host starts without what it held, and every client is told in the banner (`PartFailure.Part.savedState`), with where the file is. Before the fix the host took it for empty and wrote over it within a second, or at the next pairing, and said nothing. `PartFailureTests`, `ReviewSubHostStateTests`; the banner on the Mac `UnreadableStateTests`, on the iPhone `BADSTATE=only scripts/test/test-ios.sh "iPhone Air"` | H |
| HOST-17 (#306) | The app's Restart Host, the port held by no host or by a program that is not one | Pressed | Nothing is stopped, and it is said why; the next time the host dies is counted as a death. Before the fix nothing was said, and the next death was taken for the restart. The button is offered only while the app's own host answers on the port (a program that is not one gets #204's banner first), so the other cases come only from a race: what Restart Host does with what it finds (`DaemonLauncher.restart`) is tested, its use in the app read. `RestartHostTests` | H |
| HOST-12 (#121) | The app as shipped, its own host left running from an earlier release (`--app-version 0.0.1`): built from other sources (`--host-revision`), then from the same ones | Open the app | Other sources: a banner says the host is from AgentTerm 0.0.1, older than the app, and Restart Host… asks, then starts the app's own, and the banner goes. The same sources: nothing is said, a release that changes nothing of the host asks for no restart | M, P |
| HOST-3 | A host with two sessions, `build` and `tests` | The host is killed (SIGKILL), and another is started on its state folder and port | Every client is told that the host stopped, about when, that `build` and `tests` ended with it, and that it was started again; so is a client that connects later, also after the host is restarted on purpose. Dismissed on one client, it is gone from all and not sent again | H |
| HOST-4 | A host with two sessions | It is stopped as asked for (SIGTERM: Restart Host, replacing another copy's host, logging out), and started again | Nothing is reported | H |
| HOST-5 | The Mac app on its host, a session `build` running | The host is killed | The app starts its host again by itself and shows a banner: the host stopped unexpectedly, was started again, and `build` ended with it. Dismiss takes it away here and on the host | M |
| HOST-6 | The Mac app on its host | The host is killed three times within sixty seconds | After the third the app does not start it again: it says the host keeps stopping, how often, why the last one stopped (it was killed), and offers Try Again, which starts it; the new host then reports the three | M |
| HOST-7 | The app's port held by something that is not a host | Open the app | The host it starts cannot listen there; the app says it could not be started, with the host's own words why, and offers Try Again | M |
| HOST-9 | A host started again each time it died, by launchd with the app closed | It dies three times within sixty seconds; then the user asks for it (Try Again) | The host after the third does not run: it exits with status 0, so launchd leaves it, and the third report says it keeps stopping. After Try Again it runs, and one more death does not break it | H |
| HOST-8 | The host on the Mac died with two sessions before this one started | The iPhone connects | A card says "The host on <Mac> stopped unexpectedly … and was started again", names the two sessions that ended, and goes once dismissed | P |

### Pairing and devices

| ID | Input | Action or event | Expected response | Checked by |
|---|---|---|---|---|
| PAIR-1 | A pairing code on show | It is used once; used again; five minutes pass; the window closes | It pairs one device; every later use is refused | H |
| PAIR-2 | A pairing link | Open it on the iPhone | The iPhone is paired with a token of its own and shows the Mac | H, P, X |
| PAIR-3 | A paired device's client | It asks for a pairing code, or to remove a device | The host refuses: only the Mac's own client may | H |
| PAIR-4 | A way to this Mac, or none | Open the pairing window | A code, or that no device can reach this Mac and what to do | M |
| PAIR-5 | A paired device connected | The Mac removes it | It is disconnected at once and has to pair again | H, M (a paired Mac) |
| PAIR-6 | The iPhone paired with one Mac | Pair a second; switch between them | Both are listed; each shows its own folders and sessions | P |
| PAIR-7 (#157) | A device that paired as an iPhone | The host restarts; it signs in saying it is an iPad | The list of paired devices has it as an iPhone, then as an iPad | U |
| PAIR-8 (#268) | Addresses in 100.64.0.0/10 that are not Tailscale's: another VPN's tunnel listed before Tailscale's (Cloudflare WARP), a carrier's on `en0`, any on a Mac without Tailscale | The host looks for its Tailscale address; the pairing screen asks | Only the address Tailscale says is its own (`status --json`, `TailscaleIPs`, asked off the host's queue), or when it cannot be asked one on a tunnel of a Mac with Tailscale; on a Mac without Tailscale, none, and no pairing code is offered. Before the fix the first address in the range was taken. `ReviewCoreTailscaleTests` | H |
| PAIR-9 (#279) | The iPhone pairing with a host from a link, another Mac paired already | The host answers anything but its pairing, or "invalid token" | Only `paired` or an error is taken while pairing; "invalid token" never forgets the Mac on screen. Before the fix a host that answered so made the iPhone forget its real Mac | hand |
| PAIR-10 (#279) | A pairing link opened from elsewhere (a web page, another app, the tests' `open`) | Opened | Asked first, naming the Mac, its host and port (`PairingWords`); paired only on Pair, nothing on Cancel. A code scanned in the app's own Pair screen is not asked about. Before the fix any link paired at once and dropped the connection to the Mac on screen. Every iPhone UI test that pairs says Pair | P |
| PAIR-11 (#308) | A paired device listed in the Mac's pairing window | Remove… pressed; Cancel; then Remove… and Remove | The question (`DeleteWords.deviceTitle`) comes first; Cancel keeps the device; Remove takes it away. Before the fix one click removed it. `MoreWindowTests.testRemovingADeviceAsksFirst` | M |
| PAIR-12 (#279) | The iPhone on a paired Mac | A pairing link to it whose code the host refuses is opened, and Pair answered | Said in the host's words; nothing is paired or kept of it; the computer that was paired is still connected, its session listed, and another starts on it. `BADLINK=only scripts/test/test-ios.sh "iPhone Air"` | P |
| PAIR-13 | The iPhone with no Mac paired | Its pairing screen; Copy Link | It says a Mac with macOS 14 or later is needed, and nothing else on the same network, and offers to send or copy the Mac app's link and to get Tailscale; Copy Link says it was copied. `FlowTests.testPairStartSessionAndType` | P |
| PAIR-14 | The Mac's pairing window, no way ever chosen (`AGENTTERM_LOCAL_ADDRESS=::1` stands in for its address on the local network, for the tests only) | It opens; Local Network, then every way turned off; one turned on again | One code is there at once, with nothing chosen, and under it each way with whether it is ready and a switch; with every way off there is no code, and it comes back by itself | M |
| PAIR-15 | The iPhone, never asked whether AgentTerm may use the local network | It pairs over Local Network and iOS asks; Allow, or Don't Allow | The connection waits while the question is on screen and goes on by itself once allowed; refused, the app says where to allow it. A Mac that is off is still said at once. `LocalNetworkPermissionTests`; the question itself only a real iPhone asks, by hand | H |
| PAIR-16 | A code on show, eight devices paired | Open the Mac's pairing window | It ends on the screen, Done with it, the title and Done staying while what is between them scrolls; the code is beside its steps, so the devices are in sight. Before, Done was 95 points under the edge of the screen and nothing scrolled: seen failing, then passing | M |
| SET-6 (#155) | A Mac showing another Mac, whose host has stand-in agents | Settings: Agent Hooks, Install Claude Code; Shell | Install offered and run, then Remove; the shell's program there. The iPhone had the same until 2.0 | H, M |

### Another Mac

A second host stands in for the other Mac, with a project of its own.

| ID | Input | Action or event | Expected response | Checked by |
|---|---|---|---|---|
| REMOTE-1 | The other Mac's pairing link | Choose Pair with Another Computer, paste the link | The other Mac is on screen and named in the menu | M |
| REMOTE-2 | Paired | Look at the folders | The other Mac's folder is listed and this Mac's is not | M |
| REMOTE-4 | The other Mac's home with `Sites/blog` | Press Add; go into Sites, into blog; press Add This Folder | The other Mac's list has the folder and it shows here | M |
| REMOTE-5 | A session started on the other Mac from here | Switch to This Mac, then back | This Mac shows its own folder; back on the other Mac the session is still running | M |
| REMOTE-6 | The other Mac on screen | Quit the app and open it again | It comes back to the other Mac | M |
| REMOTE-7 | The other Mac on screen | Look for Pair Device | It is not offered | M (Pair Device), hand (Show in Finder, Restart Host) |
| REMOTE-8 | Paired | The other Mac removes this one from its devices | A message says so, the other Mac is forgotten, and this Mac is on screen | M |
| REMOTE-16 | A session on this Mac, so its host has a tab to arrange | Pair with the other Mac, start a session there, come back | The other Mac's host was never told of this Mac's tab, and this Mac's arrangement is as it was | M |
| REMOTE-18 | The app last on the other Mac, and this Mac's host not running, as after a restart | Open the app | It comes back to the other Mac, and this Mac's host is started all the same; in a test, that host listens on 127.0.0.1 only (`AGENTTERM_LOCAL_ONLY`, #179): before the fix it listened on the Tailscale address too | M |
| REMOTE-19 | The other Mac on screen, a session `deploy` running there | The other Mac's host is killed and started again there | A banner says that the host on the other Mac stopped unexpectedly and was started again, and that `deploy` ended with it, rather than an empty list | M |
| REMOTE-33 (#292) | A host that sends a message a client cannot read; a figure of the Mac that is no number or infinite | Received; sent | Said once a connection in both apps' banner (`HostErrorWords.unreadable`), and what comes after it read as ever; a number that is no number is written as text and read back. Before the fix the first was dropped without a word, and the second made the whole message an empty frame. `ClientUnreadableTests`, `ReviewMessageTests` | H, U |
| REMOTE-35 (#270) | A client that signed in, attached to a session that prints 30 MB | It does not read for 8 seconds, then reads | The host keeps at most `HostServer.mostUnsent` (8 MB) waiting for it, and once it reads, catches it up from where it had all: every line once. Before the fix the host kept all of it (19 MB in the test; 460 MB in 10 s with `yes`, then the host stopped). `SlowReaderTests` | H |
| REMOTE-36 (#274) | A host whose Tailscale address cannot be listened on (a stand-in address, 127.0.0.2, no address of the Mac's) | Its listener is tried every 0.3 s; then the address is one it can listen on (::1) | Every client is told once, a failure of part `listener` with the address and why, not again at each try; it is taken back once the host listens. Before the fix nothing was said. A loopback listener failing after the start (the host stops, its marker saying why) is not made to happen by a test: the marker's reason is. `ListenerFailureTests` | H |
| REMOTE-36a (#274) | The app's own host, and the iPhone's first Mac, given a stand-in Tailscale address it cannot listen on (`AGENTTERM_TAILSCALE_ADDRESS=127.0.0.2`, for the tests only) | The window, its pairing sheet, and the phone's Sessions are looked at | The banner of both apps and the pairing sheet say it with the address, whole: on the sheet the warning was cut to one line, on the phone the headline gave way to the details when three cards were shown | `ListenerFailureBannerTests`; `BADSTATE=only` (`listener-failed`) | M, I |
| REMOTE-40 | No way ever chosen (::1 stands in for the local network's address); then what an earlier release kept of the ways | The Mac's app asks for the ways; a device connects on the local network | Both are on and it listens; Tailscale turned off before stays off, and a way that was off only because nobody had turned it on is on | H |
| REMOTE-41 | The local network turned on | A device pairs with a code, comes back with its token, and reads 60,000 lines a session prints; it asks to turn a way on | Paired and back, every line there and in order; refused, as only the Mac's own app may | H |
| REMOTE-42 | A device paired over the local network | Its token, then the Mac's own, said there in the open; the Mac's own inside a channel | Let go without an answer each time | H |
| REMOTE-43 | The same device, removed on the Mac; a code used already | It comes back; the code is used again | Told the Mac does not know it, and nothing is forgotten; told the code is invalid | H |
| REMOTE-44 | The local network on | The host restarts; then the way is turned off | Still on after the restart; turned off, its device is let go at once and nobody answers | H |
| REMOTE-45 | A stand-in for a host of an earlier release, which answers no greeting | A device that may do without a channel (Tailscale), and one that may not | The first then says its `hello` as before; the second says nothing in the open and closes | H |
| REMOTE-46 | Addresses of every kind on Wi-Fi, wires and tunnels | The host looks for each way's | Private ones on `en*` for the local network, never a public one or a tunnel's | U |
| REMOTE-47 | Two sides with the same secret, another, a changed or repeated message, messages of 0 to 4 MB and more | They greet and speak | Only the same secret opens; the published Noise vector comes out; whole messages arrive, and one over 4 MB ends the connection | U |
| REMOTE-48 | A device paired over the local network, told of a second way | It connects where both work; where the first never answers; after the first is turned off on the Mac | The local network where it works, else the other by itself, within 4 seconds when the first is silent and at once when it is refused; what was sent meanwhile arrives, and the way left behind says nothing more | H |
| REMOTE-49 | One code holding several ways, the first dead or not | A device pairs; the code is used again | Paired by the way that works, the code said on that one only; used again it is refused, said once | H |
| REMOTE-50 | Another machine at the Mac's name on the local network, which refuses, talks nonsense or says nothing | The paired device connects | It is told a greeting and nothing else, no token; the device goes on to the Mac by the other way, with no error | H |
| REMOTE-51 | A connected device | It asks where else the Mac is; Tailscale connects on the Mac | Told at once, and again by itself when that changes, never twice the same; the Mac's own app is refused | H |
| REMOTE-52 | A host on Windows: its shells and folders have paths with `\` and a drive | Settings > Shell, a session's folder and a notice are shown on the iPhone or the Mac | Each is named by the last part of its path, never the whole of it; a `\` in a Mac's file name parts nothing. `HostPathTests` | U |
| HOST-40 (#327) | A session running `yes`, its client reading | 6 seconds | At most `HostServer.mirrorMostBehind` (4 MB) waits for the session's screen emulator: the program is made to wait, early enough for what was read ahead of it to fit. Before the fix 56 MB did, growing without end. `FastPrinterTests`; PERF-12 in `docs/PERFORMANCE.md` | H |
| FOLDERS-1 (#264) | `CLAUDE_CONFIG_DIR` and `CODEX_HOME` set, in the host's environment or only in the login shell | Setup, the sessions' names and usage, the configured model | Each uses the folder the agent uses: the status line in the Claude folder, the hooks and sessions in Codex's. `AgentFoldersTests` | H |
| REMOTE-34 (#301) | A macOS notification of one Mac (this one or another) in Notification Center; another Mac switched to | It is answered, a choice pressed, or clicked; then another Mac is switched to | Answered or clicked while its Mac is not on screen, nothing is sent and it is said which Mac it is of; switching takes away the left Mac's notifications; two Macs' notices of the same number are two notifications. Before the fix it acted on the Mac on screen, a notice of the same number, and one replaced the other. Not driven by the UI tests (a notification cannot be answered through accessibility) | hand |

### iPhone only

| ID | Input | Action or event | Expected response | Checked by |
|---|---|---|---|---|
| HOME-1 | Two computers paired, a session started on each | Look at Sessions | Both are connected, each under its own name with its way and its sessions, in the order they were paired; what is to say of one (its version) is under that one only | P |
| HOME-2 | The same | One is picked over the list, then All | Its sessions alone, then all again | P |
| HOME-3 | Three sessions on a computer, one in a folder of its own | Move Down from a row's menu; that row dragged onto the first | The order changes each time, and is the same after the app starts again: the iPhone keeps it, and the computer is not told. `ARRANGE=only scripts/test/test-ios.sh` does it alone. A drag in a test goes up and slowly: the row's menu opens under it and takes a finger that goes down | U, P |
| HOME-4 | The same, one computer's host stopped | Look at Sessions; then at the + | Under its name: not reachable, when it was last seen, why in words (`ConnectionReasonTests`), what to do, Try Again. The other's sessions stay, no alert comes up, and nothing can be started on the one that is gone | U, P |
| HOME-5 | A stand-in Claude Code that asks to run a command, twice | Allow, then Deny, pressed in the list | It is under Needs you, above the computers, with the whole command; allowed, it says it is done; the agent got Return and then Escape, as in its terminal. `ALLOW=only scripts/test/test-ios.sh` | P |
| HOME-6 | A computer that does not answer | It is tried again and again | At once, then every 3 seconds while a session of it is on screen; else after 3, 6, 12, 24 and then 30 seconds. `RetryPaceTests` | U |
| HOME-7 | A computer's name touched, in the list or in Settings | Look at its screen | How it is reached, how many sessions, which agents, and forgetting it; no switch of its own settings | P |
| HOME-8 | Three computers, no web page opened since the app started | One is forgotten | It asks first; that computer is gone, the others stay, and the app goes on. Before the fix WebKit ended the app, as nothing of it had run yet (`PRO=only scripts/test/test-ios.sh`) | P |
| IOS-1 | A shell with a command in its history | Press Up, then Return, in the key bar | The command runs again | P |
| IOS-2 | A shell open | Write `echo Xin chào tiếng Việt: ờ ữ ẩ đ` in the message field, press Send | The terminal shows the text as written | P, H |
| IOS-3 | Text in the message field, the keyboard up | Press the hide keyboard button, at its edge too | The keyboard goes; the text stays. Before the fix only the sign in its middle took the finger | P, L |
| IOS-4 | A session open, the phone on its side | Bring up the keyboard | There is still terminal to see, and a way back without the navigation bar | L |
| IOS-5 | The computer's home with folders | +, Another Folder…, pick one, Shell, Start | The shell starts in that folder | H, P |
| IOS-6 | The Settings tab in front | The Mac answers with an error | The message shows over whichever tab is in front | P |
| IOS-7 | Two computers paired | Look at the two tabs | Sessions and Settings, which lists the iPhone's own parts (Notifications, Terminal, Key Bar, Saved Prompts, Dictation, Read Aloud, App Lock, Privacy), each a screen, then both computers; nothing of a computer's own settings | P |
| IPAD-1 | The app on an iPad Pro 13-inch simulator (#88) | The whole of the iPhone's test, `scripts/test/test-ios.sh "iPad Pro 13-inch (M5)"` | Everything the iPhone does, done the same; the tabs in the bar that floats at the top | P on the iPad |
| IPAD-2 | The sessions' list on the iPad's screen; then the app narrowed by Split View | Look at it | The list and Settings keep a column of 760 points in the middle, their background and scroll bar at the edges; narrowed, they fill it as on the iPhone. A terminal takes the whole width. Narrowed by the window's handle from 1,032 points to 375, the list went from 728 to 343 (2026-11-15) | P on the iPad (the list's width); `NARROW=only scripts/test/test-ios.sh "iPad Pro 13-inch (M5)"` narrows the window by its handle, and makes it whole again |
| IPAD-3 | The app on an iPad | Read Settings, the pairing screen and the messages that name the device | "this iPad", not "this iPhone" | P on the iPad (Settings) |
| IOS-9 | A stand-in Antigravity's session in the list, its state not known | Touch the mark on its row | A popover with the note in the Mac's words; the session does not open. Before the fix the words were only the mark's accessibility label (#87) | P |
| IOS-10 (#83) | An entry of an open menu, the list drawn again meanwhile | Keep the finger on the entry 4 seconds, then lift it (`MENU=only MENU_HOLD=4` counts it again and again) | The entry is chosen and the menu goes. Before the fix the menu was made anew under the finger whenever the list was drawn meanwhile, and the entry was not chosen, the menu staying open | P |
| IOS-11 | Three shells in the project, one in another folder | Look at the list | They are rows of the computer's like any other session, each with its folder's name, under no heading of their own | P |
| IOS-8 | A program that asked for bracketed paste, and one that did not | Send a message of more than 64 characters, one of several lines, one of a few characters | The long and the multi-line one go inside bracketed paste, then Return 80 ms later, to the program that asked; everything else typed as it is, lines ended with Return. Before the fix Codex 0.169 kept a single line of 437 characters in its input, the Return a new line in it. An agent that asks is answered from the place to answer (IOS-12), typed as the host types an answer (`AgentAnswer`) | H (`SentTextTests`); with the real agents, the same bytes through a throwaway host, on 2026-11-15: 4,000 characters submitted in Claude Code 2.1.325, Codex 0.169.0, Copilot CLI 1.0.112 and Antigravity 1.5.8 |
| IOS-14 (#248) | Text sent as a paste (a message, a file's name dropped in a terminal) holding an end of paste cut in two around another (`ESC[20` `ESC[201~` `1~`), an Escape, a Control C | Sent to a program that asked for bracketed paste | One paste, to its end: every end of paste is taken out until none is left, and no control character but a tab and the ends of lines goes in. Before the fix one pass made a new end of paste of the pieces, and what followed it, Returns included, was typed. To a program that did not ask for it, the text is typed with none of them either. `ReviewSentTextTests` | U |
| IOS-12 (#232) | A prompt written in the message field of a stand-in Claude Code's session; the stand-in then asks a question with two choices | Press Send; press Answer the Agent, write in the answer's field, go back to the prompt and to the answer again; pick the second choice; once the agent is done, press Send | The button comes when the agent asks. Send does not send the prompt and says the agent is waiting for an answer; the prompt keeps its text. The place to answer shows the question and its choices; each text is kept while the other is shown. The choice goes in as the answer (the keys of the second choice), named with the state it answers; once the agent no longer asks, the place goes and the prompt is back as it was, and is sent then. Before the fix Send typed the prompt into the session, and the agent took it as its answer: seen failing in `ComposeSendTests` against a model of that behaviour (prompt always sent), then passing | H (`ComposeSendTests`); P (`ASK=only scripts/test/test-ios.sh`, which checks what the stand-in received: the answer while it asked, the prompt only after; not run yet) |
| IOS-15 (#276) | The iPhone app in the background, its connection held by iOS or closed | A reply or a press on a notification, or an answer from the app's own | Sent only after the Mac said its sessions again on a connection proved alive (`list`); a reply to what the agent no longer asks is said moved on then, not before. Before the fix it was judged against the sessions from before the app slept, and lost. By reading; a real iPhone with a TestFlight build | hand |
| IOS-16 (#277) | A push with choices that arrives while the app is not running | A choice pressed, which launches the app | The choice is sent: its words are in the notification itself, the categories are added to what iOS keeps, and the notifications' delegate is made as the app finishes launching. Before the fix the app's start replaced the extension's categories and the press was dropped. A real iPhone with a TestFlight build | hand |
| IOS-17 (#278) | The iPhone app in the background | A reply from the lock screen | Sent without saying the app is in front: the Mac goes on telling it through Apple. Before the fix the next notifications came only over the connection of the sleeping app. A real iPhone with a TestFlight build | hand |
| IOS-18 (#280) | The Mac not reached (`OFFLINE=only`: the shell touches a file at which the host is stopped) | A message written and Send pressed in a shell; then Escape and Tab on the key bar | The message kept, `ComposeWords.notConnected` said under it; the keys dropped and `ComposeWords.keysNotSent` said once. Before the fix the note was shown only while an agent asked, and the keys went nowhere without a word | `typeWhileTheMacGoes` |
| IOS-20 (#284) | Dismissals, answers and opens kept for a Mac not reached; another Mac picked | The other Mac connects | None of them is sent to it; dismissals wait for their own Mac. Before the fix they went to the next Mac, whose notice of the same number was handled | hand |
| IOS-24 (#328) | Two banners on show on the iPhone (the host died; its settings could not be read) | The Sessions tab looked at | The banners are above every tab, in room of their own: the list starts under the last of them, and the Mac's name in the navigation bar shows. Before the fix they floated over the tab, hiding its title and the top of its list. `BADSTATE=only scripts/test/test-ios.sh "iPhone Air"` | P |
| IOS-25 (#283) | A Mac paired on the iPhone, its host gone; another paired | The first forgotten, from its screen in Settings | It is tried over a connection of its own, to stop its pushes, and when it cannot be reached in 8 seconds `PushWords.notToldToStop` says so, with what to do on that Mac. One reachable is told (`pushUnregister`) whether or not it is on screen; pairing a Mac again removes what was kept under its former id. Before the fix only the Mac on screen with its pushes on was told, and nothing was said. `UNANSWERED=only scripts/test/test-ios.sh "iPhone Air"` | P |
| IOS-26a (#320) | A notification for a question with nine choices | Build its action category | The first action accepts a written reply and the nine choices follow in order | `NoticeActionTests` | I |
| IOS-30 | What was written in the message field; words heard that change, then are settled; the languages a device knows | Put together; the language picked | What is said follows what was written, with a space where the script has one; the user's own pick first, then the device's languages, then American English. `DictationTests` | U |
| IOS-31 | A real iPhone on iOS 26 or later, a session open; the microphone allowed, then refused | The microphone tapped and something said, in Vietnamese and in English; typed in the field meanwhile; Send pressed; the app left | The words come into the field as they are said and nothing is sent before Send; typing, Send and leaving end it; refused, the reason and what to do are said | hand |
| IOS-32 | iOS 26 or later | Settings > Dictation | It follows the device until another language is picked, which is then shown and listened for | P |
| IOS-33 | A Claude Code session; no saved prompt | Two are saved from the +, one without a name; both picked; they are put in another order, changed and deleted, there and in Settings | The one without a name is called by its first line. Each picked goes after what is written and nothing is sent. They are kept, in their order, after the app starts again. `PromptsTests`; `PROMPTS=only scripts/test/test-ios.sh` | U, P |
| IOS-34 | The same | The message is sent; Recent is opened from the +, one held and saved; all deleted in Settings | It is there, the newest first and once, 50 at most, none of over 10,000 characters; nothing that was only picked. A shell's are not kept (by reading) | U, P |
| IOS-35 | The key bar as it comes | In Settings > Key Bar Control C is moved first, Escape taken out, Control O and Option T added; the app started again; Reset | The bar is so over the terminal, and a key taken out is offered again; Reset brings back the 13. A name this version does not know is left out. `KeyBarLayoutTests`; `PROMPTS=only` | U, P |
| IOS-36 | The simulator's Face ID; a stand-in Claude Code that asks while the app is open | App Lock turned on; the app left and opened, looked at by a face that is not known, then by one that is; the app left, a choice pressed in the notification; App Lock turned off | It asks for Face ID to turn on. Locked each time it was left, and nothing behind the lock is found; another face does not open it. The choice opens the app, and reaches the agent once it is unlocked. Off, it does not ask. `AppLockTests`; `LOCK=only scripts/test/test-ios.sh` | U, P |
| IOS-37 | A Claude Code session that writes down each size its terminal is given | The keyboard up, then down | Up, the usage band is gone and the line under the title says "Week 62% left"; down, the band is back. One new size each way. `PROMPTS=only` | P |
| IOS-38 | A real iPhone with App Lock on | The app switcher looked at; a reply written from the lock screen; "Send to Agent" asked of Siri; the passcode used for Face ID | Nothing of the app in the switcher; the reply sent once the app is unlocked; Siri says to open the app and unlock it; the passcode opens it | hand |
| IOS-39 | A stand-in agent that keeps what it is sent; the simulator's photos | Three picked from the +, one taken out, the phone turned and back, a message written, Send | Two are over the field, then gone. The agent received each path as a paste of its own, then the words, then Return; each file is a JPEG of 2048 pixels at most with nothing of the camera's in it (`check-pictures.py`). `FILES=only scripts/test/test-ios.sh` | P |
| IOS-39a | Claude Code, Codex, Antigravity and Copilot CLI themselves, by hand | Two and five pictures with a word in each, sent as the app sends them | Each answers with the words | H |
| IOS-39b | A program named `claude` run by hand in a shell; a picture over the field | It ends, a message is written, Send | It says that no agent runs there; the message and the picture stay, and the shell is sent nothing. `FILES=only` | P |
| IOS-40 | A stand-in agent that shows paths of its folder | A Markdown file, a picture and a file that is not there are touched; a link to another file followed | The file is shown with its table, tasks and the picture beside it; the link opens the other and Back returns; the missing one says so. `FILES=only` | P |
| IOS-41 | The same, and a web server on the computer with a WebSocket; no Pro | Its address is touched; a link, Back and an alert of the page used; the app left and opened again; four more pages, then another | The page and its WebSocket come through the connection, asked at a port of the phone's own; it goes on after the app was away. Each says how many free pages are left, and the sixth offers Pro. `FILES=only` | P |
| IOS-42 | Vite and Next.js themselves, by hand | Their page opened in the simulator; its source changed on the computer | The page changes by itself | P |
| IOS-43 | A real iPhone | A picture taken with the camera and one pasted from another app; a page opened over Tailscale away from home | Both reach the agent; the page opens at the computer's own port number | hand |
| IOS-22 (#287) | The drafts of messages on the iPhone; the paired Macs in the Keychain | Kept; the Macs saved; the Keychain not readable as the app starts | The drafts in files of the app's own, protected until the first unlock and out of the backups; the Macs changed in place, never deleted first, and not written over while they could not be read. Before the fix the drafts were in the preferences, in every backup, and a failed save or an unreadable Keychain lost every paired Mac. The Keychain part with a Keychain of the test's own, `PairingStoreTests` (`PairingStore` is in `AgentTermClient` for it); where the drafts are kept, by reading | H |

### Waiting

| ID | Input | Action or event | Expected response | Checked by |
|---|---|---|---|---|
| LOAD-1 | A slow link to the Mac | Open a session with megabytes behind it | A spinner with what is loading: "Loading the session…" | M; the iPhone by hand |
| LOAD-2 | The same, slower still | Ten seconds pass | It says that it is taking longer than usual, and offers Try Again where that can be done | M; the iPhone by hand |

### What the agent is doing

| ID | Input | Action or event | Expected response | Checked by |
|---|---|---|---|---|
| AGENT-1 | What Claude Code tells its hooks, as recorded | A prompt; a question (`AskUserQuestion`); a command that runs; one that asks permission; the end of the turn | Working; waiting for an answer, with the question and its choices; working; waiting for permission, with the command; done, with the end of what it said | H |
| AGENT-2 | What Copilot CLI tells its hooks, as recorded | The same | The same, done without what it said; a question's choices from its form | H |
| AGENT-3 | What Antigravity tells its hooks, as recorded | A model call; a question; a command; the end with nothing running | Working; waiting for an answer; not known while the command runs; done. Its `PreToolUse` hook answers "allow" | H |
| AGENT-4 | What Codex's documentation says its hooks are told | A prompt; a permission; the end; an interrupt | Working; waiting for permission, in its own words; done; not known | H |
| AGENT-5 (#129) | Each agent | `agenttermd setup` writes its plugin | Its hooks, the start's among them, each running `agenttermd hook <agent> <event>`, the same for every session; none for Codex; nothing of a session in it (AGENT-13) | U |
| AGENT-6 | A stand-in agent telling its hooks through `agenttermd hook`, two devices, and a shell | It works, asks permission, works, ends | Each state is told when it begins, once, to both devices; a device that connects later is told the state as it is; the shell has none | H |
| AGENT-7 | A working agent | Escape alone, or Control C, is typed | Its state is not known until it says more. An arrow key changes nothing | H |
| AGENT-8 | A session of Codex and one of Antigravity | They start; then Codex's hooks report | Codex's says its state shows once AgentTerm's hooks run, and to choose "Trust all and continue" if Codex asks; the note goes when its hooks first report. Antigravity's says it cannot tell when it waits for permission. Before the fix Codex's said nothing, though Codex 0.169 asks to review hooks that are new or changed (tried 2026-11-15) | H |
| AGENT-9 | A stand-in agent that waits for permission | The Mac app shows it | A mark next to its name in the folder list and on its tab, read as "waiting for permission"; its folder's row says a session waits | M |
| AGENT-10 | The same | The iPhone shows it | A mark in the sessions list, and the state in the terminal's title | hand, until the iPhone tests cover it |
| AGENT-11 | A host that does not refresh during the test, a stand-in Claude Code | It saves that it works, then that it is done | Each state is told within two seconds, through the watch of the hooks' folder | H |
| AGENT-14 (#124, #129, #142) | Codex's config.toml with the user's own; the hooks of a released build and of a development build | Added, added again; one build's taken out, then the other's | Each build's hooks its own, each under a comment that names the build, after the user's, once each; taking one out leaves the other's and the user's as they were | U |
| AGENT-18 (#129) | Each agent | Started from its button | Nothing of AgentTerm's on its command line; what its hooks and its status line need to reach the host is in the session's environment. `AgentShellsTests` | H |
| AGENT-19 | The four real agents, signed in in the user's home | Each asked to run a command and answer, another session in front (`AGENTTERM_REAL_AGENTS=1 scripts/test/test-mac.sh RealAgentsTests`) | Each is told of in a notice, done or asking, with what it said | hand |
| AGENT-20 (#373) | A stand-in Claude Code that says what 2.1.358 was recorded to say | Its turn ends with a command and two subagents in the background; one subagent waits for permission while the other works; each ends and wakes it | Working, waiting for permission, working, done: each told once, done only after the last of them | H |
| AGENT-21 (#373) | A command left running in the background, also by a turn that was interrupted; a subagent | The user sends another prompt, and the turn ends | Done, the command running or not; still working while the subagent is. A prompt of Claude Code's own (`<task-notification>`) is not the user's | H |
| AGENT-22 (#373) | A subagent, or the main conversation, waits for permission | Another uses a tool, asks too, or ends and wakes the turn; the turn ends; then the one that waits goes on, or it is over | Waiting until then, with the question of the one that still waits | H |

### Files, pictures and web servers of the computer

| Case | Given | When | Then | Where |
|---|---|---|---|---|
| FILE-1 | A session | A device sends a picture larger than a frame | It is whole in a file only the user reads, whose path has no space; it goes with its session | H, W |
| FILE-2 | The same | What is no picture is sent, one too large, one for a session that ended | Nothing is kept, and it says why | H, W |
| FILE-3 | Files in the session's folder, in the one its program went to, and at home | Asked for by a path as a terminal shows it | The file is found: from the program's folder, else the session's, from `~`, or whole | H, W |
| FILE-4 | A missing file, a folder, another kind, one too large | Asked for | It says why, and nothing of it is sent | H, W |
| FILE-5 | Rows of a terminal with paths: alone, in brackets, with a line number, broken over rows | A column is touched | The whole path; nothing where there is none. `TouchedTextTests` | U |
| FILE-6 | Markdown with tables, tasks, code, raw HTML, scripts, pictures beside it and on the web; two megabytes of tags that never end | The page is made | As GitHub shows it; nothing that runs, and nothing asked of the web; the last within seconds. `ReaderPageTests`, `MarkdownHTMLTests` | U |
| FILE-7 | A device that asks for thirty large pictures at once | They are asked for | A few are read, the others refused with the reason, and one asked for after is read | H, W |
| WEB-1 | A web server on the computer | A page, one far larger than the window, several at once, and a large upload | All come whole | H, W |
| WEB-2 | A device that does not say what it took | A large page | No more than the window is sent, and then it goes on where it was | H, W |
| WEB-3 | A server on `::1` only, as Vite's | A page | It is reached | H, W |
| WEB-4 | Nothing at a port; the host's own port; more connections than allowed | Asked for | Each is refused with its reason; no connection outlives the device's | H, W |
| WEB-5 | Programs of the sessions, and others of the computer, that listen | A page is opened | Only the ports of the sessions' programs are told | H, W |
| WEB-6 | Addresses in a terminal | Read | The computer's own are known, `0.0.0.0` and `::` among them; no other machine's | U |
| WEB-8 | A page that was open | The app closes its ports and opens them again | The page is at the port it had | H |
| WEB-9 | A port that is taken on the device | The page, or a port it uses, is opened there | The page is at another; the port it uses is not opened at another, where nothing would look for it | H |
| WEB-7 | Rows of a terminal with addresses, also broken over rows | A column is touched | The whole address, without the punctuation after it. `TouchedTextTests` | U |

### When an agent is done or needs you

| ID | Input | Action or event | Expected response | Checked by |
|---|---|---|---|---|
| NOTE-1 | Sessions whose agents wait, work, are done | Their states change | Told once when done or waiting, again when asked something else, not while it keeps waiting; what waits is told on connecting; an ended session is forgotten | P |
| NOTE-2 | An agent waiting for permission | A reply to what it asked before; then one to what it asks now | The first is dropped and the device is told the agent moved on; the second is typed, then Return | H |
| NOTE-3 | The Mac left alone for six minutes | Its app comes to the front and goes behind; a key is pressed | Every client is told in use, not in use, in use | H |
| NOTE-7 | The Mac app in front, someone at the keyboard | The iPhone takes a session; it goes; the Mac app is used | No one is at the Mac from the iPhone's use, also once it is gone, until the Mac app is used | H |
| NOTE-4 | The Mac app with a shell in front, an agent in another session | The agent comes to wait for permission | A notice, floating over the window (#225), names the session and what it asks; Open selects it | M |
| NOTE-5 | The iPhone in the sessions list, an agent in a session | The agent finishes | iOS's banner (#66), which opens the session | hand, until the iPhone tests cover it |
| NOTE-6 | The iPhone just left, an agent asks a question | The notification is answered with a reply | The reply is typed into the session after unlocking | hand: needs a real phone |
| NOTE-8 | An agent asks a question with choices; one with more than nine; a permission | What its notification is made of | The body is the question alone; a button for each choice, the first nine at most, each standing for its choice; none for a permission | P; hand on a real phone for what iOS shows and for answering with a button |
| NOTE-9 | The Mac app in front, with a banner for an agent's session and a shell shown; a device | The agent's session is chosen in the list, then the shell again | The banner goes when the agent's session is in front, and does not come back; the device is told that it was seen | M; the iPhone by hand, until the iPhone tests cover it |
| NOTE-10 | Two devices, an agent waiting for permission | One says it saw what the agent said before; then what it asks now; a third device connects; the agent goes on and a fourth connects | Only what the agent still says is passed on, to the other device and not to the one it was seen on; the third is told on connecting, the fourth is not | H |
| NOTE-11 | The Mac app behind another app, with a banner for an agent's session | The agent's session is chosen in the list; the app is brought to the front | The banner stays, and no device is told, while the app is behind; it goes once the app is in front | M |
| NOTE-12 | The iPhone, a notification posted for an agent's session | The session is opened in the app; or it is opened on the Mac | The notification goes from Notification Center, and the banner in the app with it | hand: needs a real phone |
| NOTE-13 | An agent that finished with a long message; one with a short one; a question with choices | What its notice gives; on the Mac, the banner, then Show All, then Show Less | The end of what it said, 300 characters, and all of it to be had; the banner shows the end on up to six lines, opens out to the whole, scrolled when long, and closes again; a long session name gives way in the middle | U, M |
| NOTE-14 | Claude Code, Copilot CLI and Antigravity asking a question with three choices; a question without; a finished task; a stand-in that writes down what is typed into it | An answer that is the second choice, the first, one in other letters; one that is none of them; an answer to the others | Down for each choice before it, then Return; the user's own words after Down past the choices, with a Return first in Antigravity; text and Return for a prompt; the stand-in is typed Down and Return | H; with the real agents by hand, as on 2026-11-14 |
| UNSEEN-1 (#67) | A stand-in agent and a phone; the agent done; then working and done again with the same words | The phone says it saw the done state; the agent works; it is done again | Unseen once done, no longer once seen; working, not unseen; done again, unseen again | H |
| USAGE-12 (#130) | What each agent recorded on 2026-11-17: Claude Code's status line, Codex's `turn_context`, Copilot CLI's `session.usage_record` and `session.model_change`, Antigravity's model id | Read | `xhigh`, `medium`, `high`, `medium`, `medium`; none from a model id without a level; the bar's name is "Opus 5.5 · xhigh", and the agent's name alone when nothing is known | U |
| NOTE-15 | A finished task, its agent having asked for bracketed paste; a stand-in that does so and writes down what is typed into it | A next instruction of more than 64 characters; a short one; a long answer to a question | The long instruction inside bracketed paste, then Return; the short one and the answer typed as before. The stand-in gets the paste | H |
| NOTE-16 (#225) | The notices on show: one of an agent that is done, one of an agent that asks, one that needs permission; two done, told four seconds apart; the pointer over one; the time given by `AGENTTERM_NOTICE_SECONDS` | Ten seconds pass; the pointer leaves | The newest is on top; the done one goes at 10 seconds, each at its own time, the ones that wait never; the one under the pointer does not go, and has its whole time again once the pointer left; the variable shortens the time, and anything that is not a time leaves 10 (`FloatingNoticesTests`) | U |
| NOTE-17 (#225) | Ten notices on show, the oldest waiting, two done; ten that all wait; a notice told again; another of the same session; one handled elsewhere, one whose session is opened, one whose agent works again | An eleventh is told | The eleventh takes the place of the oldest that does not wait, never of one that waits while a done one is there; when all wait, of the oldest; ten at most. The same notice told again keeps its place and its time; another of its session takes that session's place, on top; the handled, the opened and the moved on go (`FloatingNoticesTests`) | U |
| NOTE-18 (#225) | The Mac app with a stand-in agent's session in front, a device that reads the session's size | The agent is done; its notice is dismissed | The notice floats over the terminal, at its top, in the centre, 560 points wide at most; the session's rows and the terminal's frame are the same before, while it is on show and after it is dismissed. Before the change the banner took its height from the terminal. Not run yet, so not seen failing | M |
| NOTE-19 (#225) | The Mac app with a shell in front, two stand-in agents | One is done, then the other; the newer one's Dismiss; the older one's Open | Two cards, each with its Open and Dismiss, the newer above the older; dismissing one leaves the other; Open shows the session and its notice goes | M |
| NOTE-20 (#225) | The Mac app started with `AGENTTERM_NOTICE_SECONDS=4`, a shell in front, a stand-in agent that asks permission and one that is done | The time passes, and as long again | The done one's notice goes by itself, not at once, its session still unseen; the one that waits is still on show | M |
| NOTE-21 | The Mac app started with `AGENTTERM_NOTICE_SECONDS=4`, a stand-in agent that asks permission and one that is done | Both notices on show | The done one counts down the seconds it has left ("Closes in N seconds", "8s", a line along its foot that runs out); the one that waits has none. `FloatingNoticesTests.testTheCountdownOfANoticeThatGoesByItself`; on the Mac `SessionTests.testADoneNoticeGoesAfterItsTimeAndOneThatWaitsStays`, and its picture | U, M |
| NOTE-22 | A permission for a shell command, from Claude Code and from Codex; for an edit; a command that is too long, of many lines, or with a character that reorders it | Its notice is made; Allow, Deny, other words | Allow and Deny are its buttons, without a reply; Return and Escape; other words typed as before. The edit and the commands that are not read whole have no buttons. `AgentStateTests.testAnEditIsNotAllowedAwayFromItsSession`, `AgentStateHostTests.testAPermissionIsAllowedOrDenied`, `ProtocolTests` | U, H |
| NOTE-23 | The screens of Claude Code and Codex asking for a command | That command; it wrapped; another one on the screen; only its beginning or its end; an earlier question; another row marked; another agent | Shown for the first two only. `AgentStateHostTests.testAPermissionIsAnsweredOnlyWhileItIsShown` | H |
| NOTE-24 | A stand-in that says it asks for a command, and shows it later | Allow, or Deny, before and after it is shown | Refused with a word before, the state kept; one Return or one Escape after; after Deny it no longer asks. `AgentStateHostTests.testAllowAndDenyAreTypedIntoTheAgent` | H; with the real agents by hand, `testTheRealAgentsAreAllowedAndDenied` |
| QUESTION-1 (#382) | What Claude Code and Antigravity tell their hooks when they ask three questions in one call, the second taking several choices; one question alone | It is read | Every question, with its number, how many they are and whether it takes several; one alone has none of the three. `SeveralQuestionsTests` | H |
| QUESTION-2 (#382) | Copilot CLI's form with three fields, one with a yes or no, one for words | It is saved by the hook and read | The questions in the order the fields were written. `SeveralQuestionsTests` | H |
| QUESTION-3 (#382) | The forms of the three agents, as their terminals show them, one of them 44 columns wide | Each of the questions is looked for | The shown one is found, with its marked row and its ticks; no other is | H |
| QUESTION-4 (#382) | The same forms, another row than the first marked, one choice ticked | A choice, several, words of one's own | The keys start from what is marked and ticked; none for a question that is not shown | H |
| QUESTION-5 (#382) | A stand-in that draws Claude Code's form with three questions and takes its keys (`scripts/test/demo-form.py`), 80 and 44 columns wide | Each question is answered from a device: a choice, two choices and words, words | The next is told after each; after the last the agent goes on with all the answers, no key typed in its terminal. With the real agents by hand: `testTheRealAgentsAreAnswered` | H, hand |
| QUESTION-6 (#382) | The same stand-in | A question is answered in its terminal; the device answers it too; back and on in the terminal; the last is answered there | The device follows; its late answer is refused with a word and typed nowhere; what is ended in the terminal is submitted there | H |
| QUESTION-8 (#382) | The same stand-in; the same typed by hand in a shell | Two answers to one question at once; a question passed over with Tab, the last answered from the device; words written in the form before | One answer is typed, the other refused; nothing is submitted with one unanswered; the form is still recognized, and words are not added to words; the one in the shell is answered as well | H |
| QUESTION-7 (#382) | The iPhone app, the same stand-in | The three are answered in the session | "Question 2 of 3" over each; the one that takes several has boxes to tick and Next; the place to answer stays open from one to the next; the agent is given the answers | P |
| WORK-1 | The tools Claude Code, Codex and Copilot CLI name to their hooks, as recorded | Each is taken | The kind of work it is, by each one's own names; a command and the web are over at the tool's end, a failed one's too. `AgentWorkTests` | H, W |
| WORK-2 | Two subagents that start, use tools and end; a helper of Claude Code's with no type; Copilot CLI's subagent, which says `agentStop` itself | Each event is taken | Their number; the agent's own work is not theirs; the turn goes on until the agent itself ends it | H, W |
| WORK-3 | Compacting by itself, and asked for after a turn | It begins and ends | "compacting" meanwhile, then as before; the session stays done and seen | H, W |
| WORK-4 | Turns that failed (limit, sign-in, server, an unknown reason) and one the user stopped | The notices are made | Each says why, but the user's own, which is not told; an earlier app reads it as done | H, W |
| WORK-5 | A stand-in whose eight hooks run at once through the real `agenttermd hook` | A device watches | All eight are counted; the limit is told once; no event's file is left | H, W |
| WORK-6 | Claude Code, Codex and Copilot CLI themselves, by hand (`AGENTTERM_TRIAL_WORK`) | A command, a file read and edited, a subagent, an interrupt | What is shown follows | H |
| WORK-7 | A stand-in Claude Code that runs a command beside two subagents, compacts, then reaches its limit | The iPhone's list and terminal (`STATES=only scripts/test/test-ios.sh`) and the Mac's list are read | Each says so in the same words; with the keyboard up, the title says it with what is left | M, P |
| PUSH-1 | A notice of an agent or a failure; its device's key; another key; another identifier; the longest notice | It is sealed, then opened | It opens with its key and identifier only, and cannot be read sealed; a shortened state is named whole by its digest; the longest fits in 3000 characters | H |
| PUSH-2 | A paired phone registered for push, then away; a stand-in relay | Its agent asks permission, keeps waiting, moves on, then is done; the phone comes back | A push for the question, opened with the phone's key and naming the notice; none while it keeps waiting; one that takes it back (`gone`) when the agent moves on; one for done; back, the log, and no notice again | H |
| PUSH-3 | A registered phone, away, then back | The agent asks while someone is at the Mac; later it is done with the phone connected | The Mac's app told at once, pushed once its wait is over (#234, #322); the connected phone told over its connection, not pushed, and told when it is handled | H |
| PUSH-4 | A registered phone, away | The relay answers 410, or cannot be reached | The banner of both apps says a notification to the phone could not be sent through Apple, with the relay's reason; after 410 the phone is told `pushState(.off)` when it comes back, after an unreachable relay it stays on | H |
| PUSH-5 | A registered phone | It is revoked; its agent asks | Its key is gone from `pushes.json`, which is mode 0600; nothing is pushed | H |
| PUSH-6 | A host without a relay (a development build) | A phone registers | It is told it cannot be, in the words for a build without push; the relay is not asked | H |
| PUSH-15 (#233, #234) | The released app on a real iPhone, from TestFlight, with the relay deployed; a Focus on | An agent asks and is done, the app in front then locked, in the background, the phone locked from the start; each answered on the Mac | Each notification at once, with sound, shown during the Focus (time-sensitive, once iOS was let); the Live Activity says the agent no longer asks within seconds of the answer; the host's log has a line for each push with its priority | hand: needs a real phone and a TestFlight build |
| PUSH-7 | The released app on a real iPhone, from TestFlight, with the relay deployed | Agents ask and finish while the app is in front, behind, asleep, closed; handled on the Mac; after a reconnect; with a token APNs no longer knows | Each told once, iOS's banner in front too, with its reply and buttons; taken back when handled elsewhere (when the background push arrives or the app opens); a reply from a pushed notification typed only while the agent still asks it | hand: needs a real phone and a TestFlight build |
| PUSH-8 (#234) | A registered phone, away; someone at the Mac | The agent asks; it is answered in the terminal, then is done | `noticeAlert` to the Mac and a push to the phone together, within 0.6 s of its wait (#322), the done one as much as the question: nothing else holds them back. | H |
| PUSH-9 (#234) | A registered phone, away | The agent is done; read on the Mac right after | Shown on both within 0.6 s of its wait (#322), not held back to be read first; once read, taken back from the phone (`gone`) | H |
| PUSH-10 (#190) | A registered phone, connected, that says its app went to the background (`deviceInBackground(true)`) | The agent asks; the phone comes back to the front | Pushed through the relay, and no `noticeAlert` over the connection; none on coming back, told through Apple already | H |
| PUSH-11 (#190) | A phone not registered for push, connected, in the background | The agent asks; the phone comes back to the front, twice | No `noticeAlert` while in the background; one when back in front, once | H |
| PUSH-12 (#193, #234) | A registered phone, away; someone at the Mac; the notices kept in a file | A session is killed; the host starts again; the Mac's app connects again | Pushed and `noticeAlert` to the Mac within 0.6 s, a failure not waiting (#322); after the start, neither again | H |
| PUSH-14 (#233) | A registered phone with an activity token, connected, in front; it connects again, its first connection left open and silent; the new one says it is in the background | The agent asks | Pushed through the relay, and its Live Activity through the relay, though the old connection never said it went to the background; neither connection shown `noticeAlert`. Before the fix nothing went through Apple and the test failed | H |
| PUSH-13 (#190) | A device's app going to the background and coming back | Encoded and decoded | `deviceInBackground(Bool)`, a message of its own, read from the wire as written; `appInFront`, the Mac app's, is another | U (`ProtocolTests`) |
| PUSH-16 (#267) | A relay that answers on a queue of its own, as URLSession does; a device that registers and unregisters 400 times, or is taken off while the relay is asked | The answers come | Each is taken on the host's queue; one for a registration taken off since keeps nothing and says nothing. Before the fix the targets were written from the relay's queue while the host read them, which stopped the host in 4 of 5 runs, and a revoked device was registered again by the late answer. `ReviewCorePushTests` | H |
| PUSH-17 (#272) | A device away, its notifications not taken by the relay (the Mac with no network) | Three notifications in a row | One failure while the banner is not dismissed, and the banner says the newest. Before the fix each failed notification, take-back and Live Activity update added one. `ReviewSubPushFailureTests` | H |
| PUSH-18 (#294) | The longest notice there is, in Japanese (three bytes a character): a question of 500 characters, 9 choices of 80, a name of 100, a folder of 200 | Sealed for a push | At most 2,200 bytes of JSON, 3,000 characters sealed, which the relay takes: every text is cut by the same share until it fits. Before the fix it was 4,748 bytes and 6,368 characters, and the relay refused it. `ReviewMessageTests` | U |
| PUSH-19 (#322) | A phone away, the Mac's app connected; an agent that asks for a permission, then is done | The permission answered in the session before the wait is over; the done not acted on | The first is never a notification on the Mac nor pushed, and nothing is taken back; the second is a notification on both, no sooner than the wait (`Notice.alertDelay`, 10 s; short in the tests). Before the fix each was a notification at once. `PushTests` | H |
| PUSH-20 (#317) | A phone away, told through the relay | A notification, its taking back, a Live Activity's start | What the relay and Apple can read is only: for a notification `token`, `ticket`, `expires`, `payload` (sealed for the iPhone) and `collapse` (the Mac's name and the notice's number); for a taking back the same with `gone` in place of the last two; for a Live Activity `activity` with its `token`, `event`, `mac` (the Mac's own name), `urgent` and `state` (how many agents work, ask for permission, ask, are done, failed, and the names of the sessions that wait or are done), as `PRIVACY.md` says. `PushTests` | H |
| PUSH-21 | A notification still on a device that was away | Its agent moved on, its session ended, or what it finished was seen on another device; or it still asks | Over in the first three; one that still asks, or was not seen, stays. `PushSealTests` | U |
| READ-1 (#180) | Two Macs' apps and a registered phone, away | A notice read on one Mac | The other is told it was handled; the phone's push is taken back; the phone, back, is not shown it | H |
| NOTICE-1 | A session whose agent asks, works, is done, ends | The host's notices | One for each state done or waiting, once; handled as moved on when the agent works again or the session ends | H |
| NOTICE-2 | A notice | Answered, then dismissed | Handled once, as answered; another state of the session is not handled | H |
| NOTICE-3 | Failures of a session, of push, of keeping awake | Reported | Each is a notice; only the session's alerts; dismissing the failure handles its notice | H |
| NOTICE-4 | Notices, one told to a phone through Apple | The host starts again; 30 days pass | What was told and pushed is kept, what agents asked is over, numbers are not used again; older than 30 days goes; the file is mode 0600 | H |
| NOTICE-6 (#193, #234) | A failure made a notification and shown on the Mac; nothing waits | The host's notices are read again; then it is read | Not shown again on the Mac, still to be shown on a device that was not; once read, on none | H |
| NOTICE-7 (#321) | Notices of a question, of another question and of a finished task | The first agent works again (answered in its session's terminal), the second asks something else, the third's session ends | Each is handled and read on every device, the Mac and the iPhone, and taken back from them; only the new question is unread. Before the fix moved on was handled but not read, so a question answered in the terminal stayed unread on both. `NoticeCenterTests` | H |
| NOTICE-8 | A device not connected when an agent asked, and not told through Apple | It connects | It is shown the notice, with its notification (`noticeAlert(id:notice:)`), once. `PushTests` | H |
| NOTICE-7b (#321) | The host, with the Mac's app and the iPhone's connected, a session whose agent asks | Its question answered by Return typed into the session from the iPhone; then it asks, asks something else in place of that, is done, and its session is ended | Each of the four notices is handled as moved on on both devices, and read, and a device that comes later is shown none of them. Before the fix all four stayed unread on both. `PushTests` | H |
| NOTICE-7a (#321, by hand) | The real Claude Code (2.1.331, Haiku, low effort), the user's own, in a folder of its own, its hooks given for the session (`--plugin-dir`) | Asked to ask a question with two choices; answered with Return in its terminal | The host takes the question and its two choices; the agent works again, and the question's notice is handled as `movedOn`, read on every device. Also seen: Claude Code offers "Type something." and "Chat about this" after the choices (#320) | `RealClaudeTrialTests` (`AGENTTERM_REAL_AGENTS=1`) | M |
| NOTIFY-1 (#180) | The iPhone app at its first launch, told to ask (`AGENTTERM_ASK_NOTIFICATIONS`) | Opened; Allow Notifications | A screen of its own that asks only whether the app may notify, with Not Now; gone once answered | U |
| NOTIFY-2 (#195) | The iPhone app installed afresh, iOS not asked, at its first launch | Not Now; the phone pairs; a stand-in Claude Code says it is done, and the notice is a notification at once (`noticeAlert`, #234) while it is unread; Settings; the switch turned on | iOS does not ask when it pairs, nor when the notice comes and is a notification ; "Tell me when an agent is done or needs me" is off, and "Notify me when the app is closed" under it shows off too (#211, NOTIFY-4), not only dimmed; iOS asks once it is turned on; "Notify me when the app is closed" stays off, and its footnote says this build has no push (NOTIFY-5, #212): that it shows again what it was kept at is NOTIFY-4's | P (`NOTNOW=only scripts/test/test-ios.sh`) |
| NOTIFY-4 (#211) | A switch that depends on another (`DependentSwitch`), set on or off | The switch it depends on off, then on | While that one is off it shows off and cannot be changed, and what it was set to is kept; once that one is on it shows what it was set to. Before the fix "Notify me when the app is closed" showed on, dimmed, after Not Now. `DependentSwitchTests`; on the iPhone, NOTIFY-2 | H |
| NOTIFY-5 (#212) | A switch that the system or the build stops (`DependentSwitch.stoppedBy`), set on; "Notify me when the app is closed" in a development build and in the released one | Shown | While something stops it, it shows off, cannot be changed and says why, and what it was set to is kept: in a development build, with notifications on, "Notify me when the app is closed" is off with `PushWords.notInThisBuild` in its footnote; in the released build it shows what it was set to. Before the fix it showed on, dimmed or not. `DependentSwitchTests`; on the iPhone, NOTIFY-2 | H |
| NOTIFY-6 (#213) | "Notify me when the app is closed" in the released build, set on, notifications on | iOS has notifications turned off for the app; then on | It shows off, cannot be changed and says `PushWords.notAllowed`, and what it was set to is kept; a build with no push says that instead; allowed, it shows what it was set to. Before the fix it showed on. `DependentSwitchTests`; that the iPhone reads iOS's setting when it comes to the front is not reached by a test | H |
| NOTIFY-3 (#200) | The iPhone, iOS not asked yet whether the app may notify | Pairing asks, then registering for pushes asks, before the user answers iOS's question; the user allows | Both are told yes, the first first: who asks while the question is open waits for its answer, and the settings ("not determined" until then) are read only after it. While "Tell me when an agent is done or needs me" is off, each is told no and iOS is not asked (NOTIFY-2). Before the fix the second was told no at once. `PermissionAskTests`, which `AgentNotifications.askOnce` goes by; iOS's own question is not reached by a test | H |
| LIVE-8 (#233) | Two `AgentsStatus`, the one sent last and the one to send | `priority(since:)` | High when an agent starts or stops asking, asks for a permission instead, another asks in its place, one becomes done, a failure appears, or something waits and nothing was sent yet; low when more or fewer work, a done one is seen, a failure is dismissed, or nothing changed; 10 and 5 for APNs | U (`ProtocolTests`) |
| LIVE-9 (#233) | A phone away with an activity token | An agent works, asks, is answered, is done; the activity ends | Each update says `urgent`: false, true, true, true; the end false; the host's log line names the device cut to 8 characters, the kind and the priority, nothing of the content. Seen failing with every update low | H |
| LIVE-3 | Sessions working, needing permission, asking, done seen and not, failures | `AgentsStatus.of` | Each kind counted, failures of the host and sessions only, the names of what waits and is done, the summary in words | H |
| LIVE-4 | A phone away with a start token, then an activity token | An agent works, asks, is done | Started with the start token, then updated with the activity's token, a burst in one update; with none working or waiting updated to done, not ended, then ended once that has lasted (shortened) and never started again (#180) | H |
| LIVE-5 (#192) | A registered phone, connected, with an activity token | An agent works and is done; nothing works for longer than `keptIdle` (shortened); the phone goes to the background, then closes | Nothing through Apple while it is connected; the end to its activity's token when it goes to the background, and not again when it closes | H |
| LIVE-6 (#194) | A phone away with a start token and an activity token | An agent works and is done until the activity ends; another works, then asks; the phone gives a new activity's token; the agent works again | The end to the activity's token; then `start` to the start token, not an update to the ended one; nothing more, no second `start`, while the new token is not known; then `update` to the new token | H |
| LIVE-7 (#212) | The Live Activity switch set on, iOS allowing Live Activities for the app or not | Shown | While iOS does not, it shows off, cannot be changed, and the footnote under it says `AgentsStatus.notAllowed`; what it was set to is kept and shown once iOS allows them. Before the fix it showed on. `DependentSwitchTests`; turning them off in the simulator's Settings is by hand | H; the iPhone's screen by hand |
| RELAY-1…12 | The relay, with a stand-in for APNs | A token registers, too often from one address; a push with its ticket, a forged or expired one, a payload that is not a sealed notice, a token APNs no longer knows, too many pushes, no key set; a notification taken back; a Live Activity updated, started, ended, marked `urgent` or not (#233) | A ticket, refused (429) past 5 a minute from one address and not from another; the push as it was sealed with `mutable-content`, the collapse identifier and a JWT the key's public half verifies, made once and used again; 401; 400; 410; 429; 500 that says the key is not set up; a background push; `liveactivity` to the activity's token at its own topic, priority 10 to start and for an update or end marked `urgent: true`, 5 otherwise (`urgent` not passed on), with its stale and dismissal dates; RELAY-12 (#233): a notice's alert at priority 10, with sound and `interruption-level: time-sensitive` | `node --test relay/test/*.test.js` |

### The Live Activity

| ID | Input | Action or event | Expected response | Checked by |
|---|---|---|---|---|
| LIVE-1 | Agents working, waiting, done; the switch | What the Live Activity does (#168) | Shown while an agent works or waits, whoever is at the Mac; kept, updated, for 15 minutes after all are done (#180), then left showing "done"; ended at once when switched off | H |
| LIVE-2 | The released app on a real iPhone, an agent working | The lock screen and the Dynamic Island, the app in front, behind, asleep; updates stopped | They show each count and which wait; updated while asleep, started while asleep; shown out of date when updates stop; touching it opens the session that waits | hand: needs a real phone and a TestFlight build |
| LIVE-10 (#282) | A Live Activity of one Mac | Another Mac is picked, the Mac is forgotten, or another is paired | The activity ends, and the Mac left is told to stop sending it states. Before the fix it went on with the first Mac's name over the second's agents | hand |
| WIDGET-1 | Two agents' accounts, one counting what is used and one what is left | The limits now, and after one of them reset | Each in its agent's words, the bar filled by what the words count; the one that reset says so, and is not the nearest its end. `WidgetSnapshotTests.testTheLimitsAtAMoment` | U |
| WIDGET-2 | A snapshot; the same a minute later; one with another state | When it is drawn again; whether it says the same | Now and at each reset still to come; the time alone is no change, another state is. `WidgetSnapshotTests.testWhenItChanges` | U |
| WIDGET-3 | The iPhone paired with a Mac | Both widgets are added from the home screen's gallery | Both are there; the one of the agents names the Mac and says from when (`WIDGET=only scripts/test/test-ios.sh`) | P |
| WIDGET-4 | An account whose service has not answered, or could not be asked, and sessions of its agent that recorded their limits | The widget of the limits is drawn | It shows the limits of the session whose limits end last, as the band under its terminal does; an account whose service answered is shown by that. `WidgetSnapshotTests.testLimitsTheServiceDidNotTellComeFromTheSessions` | U |
| WIDGET-5 (#362) | Sessions that ask, that work, that are done and not seen, done and seen, and one that said nothing; a list kept by an earlier release | The widget of the agents is drawn, with room for all of them or not | Each of the first three kinds is listed once, with what it does, those that wait first; where not all fit, each kind keeps a row; a new title is drawn; without a list the counts are said. `WidgetSnapshotTests.testTheSessionsItLists`, `.testTheRowsThatFit`, `.testASnapshotOfAnEarlierReleaseIsRead` | U |
| WIDGET-6 (#362) | The wide widget of the agents on the home screen, listing a session that asks; the app ended | The session is touched in the widget | The app opens on that session, not on the list (`WIDGET=only scripts/test/test-ios.sh`) | P |

### AgentTerm Pro

| ID | Input | Action or event | Expected response | Checked by |
|---|---|---|---|---|
| PRO-1 | No computer paired, one, two, three from before; Pro or not | One is paired: new, or paired already | Two are free, one paired already pairs again, another takes Pro. `ProPlanTests` | U |
| PRO-2 | An iPhone without Pro paired with two computers, a store of the test's own (`clients/ios/Pro.storekit`) | A third one's link is opened; yearly is bought; the link is opened again | The second pairs without an offer; for the third the offer comes up with the store's prices; it closes once bought; the third pairs, the others stay (`PRO=only scripts/test/test-ios.sh`) | P |
| PRO-3 | A TestFlight build, a sandbox account | Each of the three bought, restored on another device, one cancelled and run out | Pro is on, on both; off again once it ran out, the Macs paired still there | hand |
| PRO-4 | An iPhone without Pro, its sessions on screen | The button beside the + is pressed; Pro is bought | The offer comes up; the button stays once Pro is on, and Settings has nothing of Pro (`PRO=only scripts/test/test-ios.sh`) | P |
| PRO-5 | An iPhone with Pro bought as yearly | The button is pressed; monthly is chosen and bought, then Lifetime | The plan is said with the day it renews, and is not sold again; then "until … then Monthly"; before Lifetime is bought it is said that the subscription stays; with Lifetime no other plan is listed. `ProPlanTests` for the words and what can be bought, `PRO=only scripts/test/test-ios.sh` | U, P |

### Siri, the watch, Handoff and Focus

| ID | Input | Action or event | Expected response | Checked by |
|---|---|---|---|---|
| SIRI-1 | Sessions that work, wait, ask, are done and seen or not; a shell | Listed, and said | First those that wait, then what is done and not seen, what works, the rest; no shell; said in a sentence that names three at most. `AgentCardTests` | U |
| SIRI-2 | A permission, a question, a finished agent, one at work, a command too long to be read | A word, a sentence, or nothing sent to each | A permission takes its own two words alone, a long command none; a question its choices or words; an agent at work nothing. `AgentCardTests.testWhatEachTakes` | U |
| SIRI-3 | A stand-in Claude Code that asks a question, the iPhone's app not running | The app's intents are run by the system: which wait, send, open | It is the one that waits; the answer reaches it as the keys of its choice, the next instruction as text; the app opens on its session (`SIRI=only scripts/test/test-ios.sh`, iOS 27) | P |
| SIRI-4 | A real iPhone | "Which agents are waiting in AgentTerm" said to Siri; the button in Control Center | Said and done as SIRI-3 | hand |
| SIRI-5 | The texts of the app's intents: titles, descriptions, short titles | Read from the source | None has "Mac" or another of Apple's names. App Store Connect refused build 1 of 0.16.0 for two descriptions with "Mac" (ITMS-90626), which it says by e-mail only once a build is uploaded. `IntentWordsTests` | U |
| WATCH-1 | 200 agents with long words | They are told to the watch | The message is smaller than WatchConnectivity takes, and is read back the same. `AgentCardTests.testTheMessagesOfTheWatch` | U |
| WATCH-2 | A watch paired with the iPhone, the iPhone's app closed | The watch's app is opened; Allow, a choice, a spoken message; the iPhone out of reach | The agents as they are now; each reaches its agent; it says the iPhone was not reached | hand: needs a real watch |
| WATCH-3 | The complication on the watch face | An agent starts to wait while the iPhone's app runs | It shows one waiting | hand: needs a real watch |
| WATCH-4 | The watch's simulator paired with the iPhone's, a stand-in Claude Code that asks | The watch's app is opened and a choice taken; then the Mac, Pro and the iPhone's app go, one after another | The agent gets the keys of the choice and is shown done, with an instruction to give; it is said each time what is out of reach or needed, never waited for without end (`WATCH=only scripts/test/test-ios.sh`). Over a stand-in link: the iOS 27.3 simulator has no `appconduitd`, so WatchConnectivity does not start in it | P |
| HANDOFF-1 | A session's activity; a session of the same number started later | It is looked up on the other device | The first is found, the second is not. `SessionHandoffTests` | U |
| HANDOFF-2 | A Mac and an iPhone of one iCloud account, released builds | A session in front on one, picked up on the other; one that ended; one of a Mac not paired | It opens; it says the session ended; it says the Mac is not paired | hand |
| HANDOFF-3 | The Mac app as it is released | It is signed (`scripts/release/release.sh mac sign`) | It carries its identifier and team, its profile fits (`scripts/release/check-mac-signature.sh`), and it starts. Without them macOS offers its session under a name the iPhone's app does not have | P |
| HANDOFF-4 | What `syspolicy_check` wrote of a signed app | It is judged (`scripts/release/check-mac-signature.sh --report`) | A profile that does not fit stops the release; an app not notarized yet does not, nor does XProtect failing on GitHub's runner, which is told. Before the fix the last one stopped the release of 0.16.0-beta.1. `MacSignatureReportTests` | H |
| FOCUS-1 | A Focus with the filter "Only When an Agent Needs Me" | An agent is done; another asks for permission | Only the second is told during the Focus | hand |

### The agents' hooks, their shells, and the shells' settings

| ID | Input | Action or event | Expected response | Checked by |
|---|---|---|---|---|
| SETUP-4 (#129) | A released build and a development build, both set up in Claude Code | The development build's taken out | The released build's plugin and status line are left; with both set up, the one set up last has the status line, and the other's is not known, not said missing | H |
| SETUP-1 (#129) | A stand-in Claude Code with a status line of the user's | Install; Install again; Remove | The command said as typed; its hooks in a plugin it installs, at the user's scope; AgentTerm's status line, the user's kept; again, all is there once; then none, and the status line the user's again | H |
| SETUP-2 (#129) | Stand-in Codex, Copilot CLI and Antigravity | Install; Remove | Codex: no plugin, its hooks in config.toml, read back with `features list`; Copilot CLI: its hooks in a plugin from AgentTerm's marketplace; Antigravity: its hooks in a plugin from AgentTerm's folder; then none | H |
| SETUP-3 (#129) | A stand-in that refuses to install; Codex that cannot read its config.toml | Install | The refusal said in the agent's own words; the config.toml put back as it was, and why said | H |
| SETUP-5 (#129) | An agent not installed | Asked; Install | Said not installed, nothing known of it, nothing run | H |
| SETUP-6 (#129) | A host with stand-in agents; the Mac's app | The host starts; the app asks; Install | Nothing run in the agents until asked; asking runs no install; the app told it is being set up, then that it is | H |
| SETUP-7 (#140) | A stand-in Codex that answers of the server its sessions share as Codex 0.169.1 does: it starts it by itself; the user had that off; it has no such server; both builds set up | Install; one from before still runs, then not; Remove | Turned off with `codex features disable daemon_auto_start`, said before Install is pressed, its hooks kept; while one runs: not set up, said, with `codex app-server daemon stop` among Install's steps, run by Install (#153), and then off; Remove turns it on again, not one the user had off, and not while the other build is set up; a Codex without one is asked nothing of it | H |
| SETUP-10 (#155) | A host with stand-in agents; the Mac's app, and a device paired through it | The Mac installs Claude Code; the device removes it | Both run, the device not refused, every client told how it went | H |
| SETUP-11 (#259) | The user's own status line; the released build set up, then the development build, then the released build again | Claude Code runs the status line | Each runs once: the build set up last, the other's relay after its own, and that one the user's own; the released build keeps the user's line, the development build the released build's. Before the fix each kept the other's and the two ran each other without end, a new chain at every refresh. `ReviewSubStatusLineTests` | H |
| SETUP-12 (#265) | Codex's `config.toml` that is there but is not UTF-8 text (one byte of Latin-1 in a comment) | Install for Codex; Codex then refuses its configuration | Nothing is written and the reason is said; the file is as it was. Before the fix it was taken for no file: replaced by the hooks alone, and deleted when Codex refused them. `ReviewSubConfigFilesTests` | H |
| SETUP-8 (#142) | Codex's config.toml with the user's own and AgentTerm's hooks; a table written where Codex 0.169.1 writes one it adds (above the comments the file ends with); hooks a build before wrote between marks, a table of Codex's between them | Install again; Remove | What Codex added is there after both, each hook once; taken out, the file is the user's and Codex's to the letter; the marks of before go with their hooks, and what was between them stays | H |
| SETUP-9 | An agent that still has the MCP server a release before 0.16.0 gave it, whose program is gone; one with a server of the user's own, or another build's | Asked; Install; Remove | It is said to be there, with what to do; Install and Remove take it out with the agent's own command; the user's own and the other build's are left | H |
| LINK-2 (#129) | A stand-in Claude Code whose hook writes its start | Its session starts | Its link: not known, then hooks heard | H |
| LINK-3 (#129) | A stand-in that says nothing | Start the session and send a message | Its hooks are reported missing after the first message and its grace period | H |
| LINK-4 (#129) | A shell; a program named `claude` typed in it, its hook said first | Typed; Control C | The shell is the agent's while it runs, its hooks heard (its state shown); then a shell again, with nothing of the agent's | H |
| LINK-5 (#129) | Each link | Said | "Waiting for the first hook", "Hooks connected", "No hook response", in the same words on both apps | U |
| LINK-6 (#129) | A stand-in Claude Code on the Mac, with no hooks | Its session | Its usage band's mark says "No hook response" once the grace is over, with what to do | M |
| LINK-7 (#129) | A stand-in Claude Code that runs its hook, started from the iPhone | Its terminal | Its usage band ends with the mark, which says "Hooks connected" | P |
| LINK-8 (#129) | A shell of the user's on the Mac; a shell of an agent's, the iPhone beside it | A shell opened with its key, as an agent typed in it does | The new shell is a session like any other: in the list and the strip, and in the iPhone's list | M, X |
| LINK-9 (#129) | A shell of the user's on the Mac | A program named `claude` typed in it; Control C | While it runs, the shell shows the usage band and the mark of its hooks; then a shell again, without them | M |
| LINK-10 (#140) | The processes of a hook as each real agent starts them (2026-11-18): Claude Code and Codex with `--no-daemon`, whose hooks have no terminal; Copilot CLI and Antigravity; Codex's shared app server; a shell between; a test that starts the hook itself; an agent that ended | Asked which agent in no terminal started it | The agent that started it is looked for past the shells; only Codex's app server, in no terminal, is found; a program that is no shell is not looked past; one that cannot be asked is not said to have no terminal | U |
| LINK-11 (#140) | A host and an agent's session; the real `agenttermd`; a program named `codex`, in no terminal, with that session's environment, as Codex's shared app server has the one of the session that started it; the same program in a session's terminal | It runs its hook of a prompt | In no terminal: the hook writes nothing, the session's link and state stay as they were. In a terminal: the hook heard, the state shown | H |
| LINK-14b | All four agents idle before their first turn | Type without submitting, submit, wait past the timeout, then deliver a hook | Hooks stay pending while typing. The unanswered submission shows No hook response. A late hook changes it to Heard | `AgentLinkTests` | H |
| LINK-15 (#172) | A stand-in whose hooks are heard when the test says; the mark's popover open from the start | The session goes on with the popover open | Its hooks waited for; then heard, green; the popover follows the mark's | M |
| HOOKS-1 (#129) | Stand-in Claude Code and Codex; Copilot CLI and Antigravity not installed | Settings > Agent Hooks; Install Claude Code; Remove | Each agent and what it has; not installed said, with no button; the commands shown, each with what it is for; Install runs them, at the user's scope; all of it there; then none | M |
| HOOKS-2 (#140) | A stand-in Codex that starts its shared server by itself, one running | Settings > Agent Hooks; Install Codex; the server stopped, the pane opened again; Remove | "Shared server on", what Install does to Codex with which command, before it is pressed, and that command among those shown, then `codex app-server daemon stop` (#153); Install for All above the agents; Install runs both; then "Shared server off"; Remove turns it on again | M |
| HOOKS-3 | A stand-in that still has the MCP server of an AgentTerm before 0.16.0 | Settings > Agent Hooks; Install | Its row says so and what Install does; then it is gone | M |
| ONBOARD-1 (#129) | Stand-in agents not set up | The app opens; Next through the steps; Skip; opens again; Install for All; opens again; Settings' Show the Onboarding Again; Don't Show This Again | Shown, step after step; shown again after Skip; not shown with every agent set up; shown from Settings | M |
| ONBOARD-2 | Stand-in agents not set up, the Mac app told to show the reporting question (`AGENTTERM_REPORTING_PREVIEW`) | Opened; the host has said the agents miss their setup; Next to Reports, Next; opened again | One onboarding, at once, whose Reports step has the question, never a sheet over another; answered by Next; opened again, no Reports step (the owner's decision, 2026-11-21) | M |
| USAGE-13 (#129) | Claude Code's settings with the user's own status line | AgentTerm's put in; run in a session and outside one; taken out | The command runs as the shell unquotes it; in a session the input is saved, outside nothing; the user's line shows either way; then the user's again | U |
| USAGE-14 | A shell; an account's service that answers | A program named `claude` typed in it | Nothing is asked for the shell alone; the account's limits come as soon as the agent is found | H |
| USAGE-15 | An account's limits; only those a session recorded; neither | What the iPhone's title says is left | The limit nearest its end, "5h 9% left"; of the session's when the account's are not known; nothing when none is. `WidgetSnapshotTests` | U |
| SHELL-1 | A host and a client | A shell program that does not run is asked for; then a program of the test's, and what is run first | Refused with why; then kept and told to every device | H |
| SHELL-2 | The settings of SHELL-1 | The user opens a shell | The program picked starts, and what is to be run first is typed at its prompt and run | H |
| SHELL-5 | A device's own looks, the Mac's or the iPhone's | A size past the ends is asked for; a font, a cursor and another number of lines are picked; the app starts again | The size stays within its ends; what was picked is kept and there again, and the fonts listed are monospaced. `TerminalLooksTests`; on the iPhone they are in Settings > Terminal (`scripts/test/test-ios.sh`) | U, P |
| SHELL-4 | Settings on the Mac | Look at General, then Shell; save what is run first; a larger size | Shell has the program, what is run first, font, size, cursor and scrollback; the host keeps what was saved; the size changes | M |
| SHELL-5 (#91) | An interactive zsh with no startup files, in a pseudo terminal | A heredoc of 25 lines of about a hundred characters written at once, 20 times | Each time the file has the text as it was sent | H |
| SHELLS-1 | Two agents and a shell in one folder | One agent's session is ended | It ends alone; the other agent and the shell go on. `AgentShellsTests` | H |
| SHELLPATH-1 | A login shell that prints its `PATH` among other things; one that says nothing | Asked for its `PATH` | Read from what it prints, asked once; none guessed for the one that says nothing. `LoginShellPathTests` | H |
| SHELLPATH-2 | The host's tests | Run | The login shell of the person running them is never started | H |

### Speech

`AGENTTERM_DICTATION_SOUND` names a sound file the app listens to in place of
the microphone, and `AGENTTERM_SILENT_SPEECH` has it read without a sound.

| Id | Given | Steps | Expected | By |
|---|---|---|---|---|
| SPEECH-1 | An answer in Markdown: headings, lists, links, addresses, a table, code | Made ready to be read | The words without the marks, a link by its name and an address by its site; no code. `SpokenAnswerTests`, `CoreTests.cpp` | U, W |
| SPEECH-2 | Words heard with a new line in them | Put in a terminal | One line, with nothing in it that is Return or another key. `DictationTests` | U |
| SPEECH-3 | Answers in Vietnamese and English; one that is all code | Read | The language is the answer's and the voice one of that language; all code is said to be, when the user asked. `AnswerReaderTests` | U |
| SPEECH-4 | A shell on the Mac, macOS 26 or later | The microphone pressed, a sentence heard, pressed again | It shows over the terminal while it is heard; then it is on the command line to its last word, and was not sent. `SpeechUITests` | M |
| SPEECH-5 | A shell; an agent that is done and said something | The speaker pressed, twice | Nothing to press for the shell; the answer is read, then stopped. `SpeechUITests` | M |
| SPEECH-6 | The Mac's Settings > Dictation, then Read Aloud | Opened; Read Answers Aloud turned on | The language, the switch, the rate and the voice are there, the switch off at first. `SpeechUITests` | M |
| SPEECH-7 | The iPhone, an agent that is done | Settings > Read Aloud looked at; the speaker over the terminal tapped, twice | The switch is off at first; the answer is read, then stopped. `NOTNOW=only scripts/test/test-ios.sh "iPhone Air"` | P |
| SPEECH-8 | A real Mac and iPhone; the microphone allowed, then refused | A sentence said in Vietnamese and in English; Return, Escape and another key pressed while it listens; Read Answers Aloud on and an agent's turn ended | As the spec has it; refused, the reason and what to do are said | hand |
| SPEECH-10 | The Mac or the iPhone, a voice picked for a language, another rate | An answer in that language is read, then one in another; the voice is one the device no longer has | The voice picked reads the first, the best there is the other, and the first too once its own is gone; at the rate set, kept within the slider's ends. `AnswerReaderTests` | U |
| SPEECH-11 | A session on two devices with Read Answers Aloud on, of the same size or not | One types, the agent is done; then the other does | Only the one that typed last reads. Both are told who drives also when the size stays: before, neither was. `AnswerReaderTests`, `EndToEndTests`, `pairing.test.mjs`; heard on a Mac, an iPhone and a PC by hand | U, H, W, hand |
| SPEECH-12 | Settings > Read Aloud, on the Mac and the iPhone | A rate and a voice picked; Play Sample pressed, twice | Nothing is heard as they are picked; then the sample, as they are set, and it stops. The iPhone's voices by `scripts/test/test-ios.sh "iPhone Air"` | P, hand |
| SPEECH-13 | The Windows app; a shell, an agent whose hooks are missing, one at work, one that is done and said nothing | Pointed at; Ctrl+Shift+R | The speaker is off, and its tip says why there is nothing to read, and for missing hooks where to install them; the key says the same. `TheSpeakerSaysWhyThereIsNothingToRead`, `TheHostIsStartedAgainFromTheNotificationArea` | W |
| SPEECH-9 | The Windows app, a shell and an agent that is done | The microphone pressed; the speaker pressed, twice; Settings > Speech | Windows' voice typing opens and writes in the terminal; the answer is read, then stopped; with no voice for its language, the app says so and where to add one | hand |

### The terminal the Mac draws

`MacTerminalViewTests`: the view in a window that is never shown, its pictures
read back pixel by pixel. `AGENTTERM_PICTURES=<folder>` keeps them as PNG files.

| Id | Given | Steps | Expected | By |
|---|---|---|---|---|
| TERM-1 | A terminal; one whose program asked for other cursor keys, for Kitty's keyboard protocol, for the mouse | Keys typed with every modifier; a drag, a double click; Command and a click on an address; the mouse used | What xterm would send, or what the program asked for; the text dragged over or the word is selected; the address is opened and nothing else is | U |
| TERM-2 | A word being composed, as Telex does with marked text | It changes, then is done | Drawn at the cursor meanwhile, sent once, when done | U |
| TERM-3 | Lines above the screen | Scrolled up while output comes, then a key; found by a word | It stays where it was; the key goes back to the end; the newest place first, then earlier ones | U |
| TERM-4 | The sixteen colors programs name, other colors, blocks, box lines, Vietnamese capitals with two marks, Japanese, Korean, emoji | Drawn; some rows changed and drawn again | The sixteen as the iPhone has them; each in its place and with ink, box lines meeting between cells; the rows drawn again make the same picture as all of them drawn at once | U |
| TERM-5 | A program that marks a frame as one (mode 2026) | Half of it written | The picture before it stays until it is whole, half a second at most | U |
| TERM-6 | The cursor as a block | With the keyboard in the terminal, without it, and hidden by the program | In the cell it is in, filled; hollow; not shown | U |
| TERM-7 (#372) | A terminal hidden with what it is in, as while Settings are on show | Output comes; it is shown again | No pictures while it is hidden; then what came is drawn, with nothing more having to come | U |

### Vietnamese input

| ID | Input | Action or event | Expected response | Checked by |
|---|---|---|---|---|
| VN-1 | Vietnamese text with combining marks | Send it through a PTY and through a session | It arrives byte for byte | H |
| VN-2 | Telex, VNI, and a tool that retypes with backspaces | Type in zsh and in each agent on the Mac | The words come out right, with nothing doubled or lost | hand (issue #4) |
| VN-3 | The Vietnamese keyboard on a real iPhone | Write in the message field and send | The words arrive as written | hand |
| VN-4 | A Vietnamese word being composed on the Mac (the built-in Telex or VNI); a Japanese one | It is drawn at the cursor | The Vietnamese word has no line under it, so it looks as it will once typed; the Japanese one keeps the line. Before, every one had it: seen failing, then passing. `MacTerminalViewTests` | U |

### The Windows app and host

| ID | Input | Action or event | Expected response | Checked by |
|---|---|---|---|---|
| WIN-1 | A host on a PC, with a code | An iPhone pairs on the local network, comes back with its token, and is removed | Paired once, let in with its token, then refused | W (`pairing.test.mjs`); hand with a real iPhone |
| WIN-2 | The local network's way and Tailscale's | A device speaks in the open; a changed message; a way turned off | Nothing in the open is answered on the local network; the connection ends; who came that way is let go | W (`pairing.test.mjs`) |
| WIN-3 | A shell | It runs, prints 5,000 lines, ends; another client attaches | Whole and in order; the exit status arrives; the second sees the end of it | W (`sessions.test.mjs`) |
| WIN-4 | A session, the window closed; a host killed; a host asked to stop | A client comes back | The session goes on; the death is reported once, with the sessions that ended; nothing is reported | W (`lifetime.test.mjs`) |
| WIN-5 | The app's terminal | Text is chosen, found, pasted, scrolled; Return with Shift | As shown; a paste cannot end itself early; Shift+Return is another key than Return | W (`TerminalTests.cpp`) |
| WIN-6 | A terminal another device sized larger than the window | It is shown; a key is typed | Whole, in smaller letters, with whose size it is; then it takes this window's size | hand |
| WIN-7 | A part of the host that stopped | It is told to the app | The words the Mac says it in (`PartFailure`) | W (`FailuresAreSaidAsTheOtherAppsSayThem`) |
| WIN-8 | Pair Device, no firewall rule; allowed | The host looks at its ways | It listens on 127.0.0.1 only; then on both ways, and the code is shown | hand |
| WIN-9 | Two apps on hosts of their own | One pairs with the other by link, types, adds a folder; the other's host is killed; the device is removed | Each side shows the other's session; it connects again by itself; it says it has to be paired again | hand |
| WIN-10 | The window with folders and sessions, a host that tells states, usage and notices (a stand-in between the two) | It is looked at beside `docs/screenshots/mac.png` | The same parts in the same places: marks of what each agent does, the usage line, notices with the newest on top, the one that is done counting down | hand, with pictures |
| WIN-11 | A folder with three sessions | The terminals are split to the right and below; a tab is dragged onto another terminal | Each shows its own session, the one with the keyboard has an edge; the two change places. What a split does is `AgentTests.cpp` | W, hand |
| WIN-12 | The settings, the panels for pairing, adding and installing | Each is opened, in a window of 1440 and of 940 points | Nothing is cut off, nothing overlaps | hand, with pictures |
| WIN-13 | The app without `AGENTTERM_QUIET`, the switch to stay on | The window is closed; its sign in the notification area is pressed | The window goes and comes back, its sessions as they were | hand |
| WIN-14 | The four agents, with configuration of the user's own | Install, Install again, Remove, in the settings and with `agenttermd-cli setup` | The hooks are added once and taken out with the rest as it was; a configuration that cannot be read is left alone and the reason said | W (`agents.test.mjs`, `HookTests.cpp`) |
| WIN-15 | A session of an agent with its hooks; one typed in a shell; one whose hooks were not trusted | It works, asks, is done, is interrupted | The state on every device; a notice once, taken back where another device opened it; the untrusted one says how to trust them | W (`agents.test.mjs`) |
| WIN-16 | An agent that asks to run a command | Allow is sent from an iPhone while its terminal shows something else, then while it shows that command | Refused with the reason; then given | W (`agents.test.mjs`) |
| WIN-17 | An iPhone in the background, a relay that stands in for AgentTerm's | An agent asks; the notice is dismissed on the PC; Apple no longer knows the iPhone; the relay does not answer and the host is stopped | A push only that iPhone can read, and its Live Activity; it is taken back; the reason is said and it is told no more; the host stops all the same | W (`agents.test.mjs`); hand with a real iPhone and the released build |
| WIN-18 | A conversation each agent keeps, a session gone on with by its id | The host looks at its file | The session has its name, model and context used | W (`agents.test.mjs`, `HookTests.cpp`) |
| WIN-19 | A push sealed on Windows | The iPhone's own code opens it | The notice, with the same digest of its state | W (`HookTests.cpp`), P (`WindowsHostTests.swift`) |
| WIN-20 | A host killed with no window open; one that keeps dying | Its watcher sees it end | It is started again with its death told; after three deaths in a row it is not, and the app says so | W (`lifetime.test.mjs`) |
| WIN-21 | A program on the port AgentTerm needs | The app is opened | The program is named, with what to do | hand |
| WIN-22 | A Mac or a PC reached by several ways; one where a stranger answers; one of another release | The app connects | The first way that answers with the right key is used; the stranger is not told anything; the other release is connected to, with a banner | W (`LinkTests.cpp`) |
| WIN-23 | A notice in Windows' own notifications | It is answered there; the session is opened on another device | The answer reaches the agent; the notification is taken back | hand |
| WIN-24 | A link to a session, opened from outside the app | It would connect or type | The app asks first | hand |
| WIN-25 | Colors, bold, faint, underlines of each kind, Chinese and Japanese, emoji, combining marks | A program prints them | As the Mac draws them, each in its own cells | W (`TerminalTests.cpp`); hand, with pictures |
| WIN-26 | A picture drawn in steps (synchronized output); a long scrollback | It is on screen; it is scrolled by keys, wheel and touchpad | It is never seen half drawn; it moves by pixels, and typing goes back to the end | W (`TerminalTests.cpp`); hand |
| WIN-27 | Files in the clipboard or dropped; words of several lines | Pasted | Quoted paths; the program is told it is a paste | W (`PathsAreQuotedForAShell`, `APasteCannotEndItself`) |
| WIN-28 | The app on a PC where nothing was set up | Opened; Return at each step; Don't show this again | The onboarding: Welcome, Folders, Permissions, Agent Hooks, iPhone; it does not come back | hand, with pictures |
| WIN-29 | The window, a panel, a menu, Settings, with no pointer | Tab, Shift+Tab, arrows, Return, Space, Escape | Each control is reached, has an edge while it is the one, and does what a click does; in a terminal, Tab is the program's | hand, with pictures |
| WIN-30 | A program that reads windows through UI Automation, as Narrator does | It lists the window and presses New Shell | Each control has its name, kind and state, the terminal its text; the shell opens | hand (with a UI Automation client) |
| WIN-31 | An agent that is done and said much | Its notice is on show; Show All | The end of what it said, then all of it, which scrolls | hand, with pictures |
| WIN-32 | Three tabs, the first on show without having been picked | It is moved to the right; pinned | It stays on show | W (`TheTabOnShowStaysWhenTheirOrderChanges`), hand |
| WIN-34 | A host that runs; none; `--way local` | `agenttermd-cli pairing-link` | A link with the ways that are ready, which pairs a device after the command has ended; the reason and a status that is not 0 | W (`pairing.test.mjs`) |
| WIN-35 | A tab, its row in the list | Each is dragged into the other's place | A mark says where it goes; the order is the same in both | hand, with pictures |
| WIN-36 | A program that prints 60,000 lines; one key typed | The host passes it on | Lines that come right after one another go out together (597 messages instead of 58,729, 0.08 s of processor time instead of 2.9 s); the echo of a key goes at once (0.3 ms) | hand, measured |
| WIN-37 | A host and a window, used the same way in rounds: sessions, clients, phones, output, menus, panels, tabs, splits, sizes | Memory, handles, threads and GDI objects after each round | They stay where they are after the first rounds | hand, measured |
| WIN-38 | A released build with a state folder of its own | An iPhone registers for pushes | Told there are none: a trial never asks the relay | hand |
| WIN-39 | A find bar that is open | The terminal gets lower; more is printed; it holds 100,000 lines with many places found | The first line stays, with the same place chosen (the library held on to the empty rows, so lines went off the top); what was found stays marked; a picture takes 0.1 ms, not 23 | W (`ASmallerSizeWhileOneFindsKeepsTheFirstLine`, `WhatIsFoundStaysMarkedAsMoreComes`), measured |
| WIN-40 | A notice that comes while the find bar is open | It is looked at | The notice stands below the bar; no text field is seen through a notice or a hint | hand, with pictures |
| WIN-41 | The window, with tabs, list and a notice | F11, and again | Everything stays in full screen, as on the Mac, and the window is back as it was | hand, with pictures |
| WIN-42 | A button, a menu, a tab | Pressed and let go beside it; the menu pressed, pulled and let go on a choice | Nothing happens; the choice is made | hand, with pictures |
| WIN-43 | Rows of a terminal of which one is written on | The next picture | Only that row is read again | W (`TheRowsThatChangedAreRead`) |
| WIN-44 | A host killed the moment it wrote that it runs | Its watcher looks | It is started again: the watcher is there before the marker is | W (`lifetime.test.mjs`) |
| WIN-45 | An event for a loop that has ended | It is posted | Dropped, and nothing of the loop is used | W (`ALoopThatHasGoneTakesNothing`) |
| WIN-46 | A folder on a computer that does not answer | It is opened in the folder sheet, while a shell is typed in; the host is stopped meanwhile | The shell answers at once (3 ms); that the folder cannot be opened is said when Windows gives up (21 s); the host stops without waiting for it | hand, measured |
| WIN-47 | A session of Claude Code, Codex, Copilot CLI or Antigravity, signed in; a stand-in for its service | The line under the terminal and its panel are looked at; the service answers another number, an error, or nothing | What the account has used and when it starts again, as the agent's own command says it; an error is told in words and the last numbers stay. Nothing is asked with no agent running, and nothing is written to the sign-in | auto (`usage.test.mjs`, `UsageTests.cpp`), pictures |
| WIN-48 | A build with a reporting service, opened the first time | The onboarding is skipped, then opened again and its Reports step answered with Next | It opens on its own with a Reports step; nothing is sent before Next; afterwards the step is gone and Settings > Privacy has both switches | auto (`ReportTests.cpp`), hand |
| WIN-49 | The same, both switches on | The app is opened, a shell and an agent started, Pair Device opened, the host killed | Each is reported once, in the words of the list in `relay/worker.js`, with nothing typed or shown and no folder. With a switch off, none of its kind | auto (`ReportTests.cpp`, `relay/test`), hand |
| WIN-50 | A development build, or one made from the source | Settings > Privacy is opened | Both switches are off and dimmed, with the line that says why; no Reports step | hand |
| WIN-51 | The app crashes: memory used wrongly, an exception nobody catches, `terminate` | It is opened again | `app.log` says the code and the places, `crash-place.ps1` names them; it is reported once, when allowed. Tried on Windows for ARM too (#379), where the stack from an exception is followed as Windows does it | auto (`ReportTests.cpp`), hand |
| WIN-52 | The installer of `package.ps1 -Trial` | It is installed; the app is opened and a session started; it is installed over; the session is looked at | It asks for no administrator; the window closes, the session goes on; the old programs are `*.old` until the next time; a pairing link opens the app | hand |
| WIN-53 | Installed, the hooks of an agent installed, start at login on, devices allowed in the firewall | It is uninstalled | It asks first. The programs, the hooks, the link, the start at login and the firewall's rule are gone, the agent's other settings as they were; the app's data folder stays | hand |
| WIN-54 (#373) | A stand-in Claude Code in the Windows host | As AGENT-20 to AGENT-22 of the Mac's host: a turn ends with a command and a subagent in the background, one waits for permission while another works | Working, waiting for permission, working, done: done once, after the last of them; a command that ran before the prompt is not waited for, nor is a wait over by another's end | auto (`HookTests.cpp`, `agents.test.mjs`) |
| WIN-55 | The window with two sessions, no agent installed, on a window station of its own | A tab is clicked, then a row of the list, then an agent on the bar; text is dragged over and Copy picked in the menu | Each is done, also after the others: the tab and the row come to the front, how to install the agent is told, the text is in the clipboard. Before the fix a click on a tab or a row was dropped and the pointer stayed taken, so that nothing after it answered | W (`TheWindowAnswersToThePointerAndTheKeys`) |
| WIN-56 | The same window | Ctrl+1, Ctrl+2; Ctrl+Shift+[ and ]; Ctrl+T; Ctrl+W | That tab; the one before, the next; a third tab with a shell; it is gone again | W (`TheWindowAnswersToThePointerAndTheKeys`) |
| WIN-57 | Codex installed behind a junction, as its own installer does it | The app is opened at the end of its installer; Codex is started | It is found and starts. Before the fix the app, the host and every session had Setup's RedirectionGuard, and Windows let none of them through the junction ("untrusted mount point") | hand (tried with two small installers that start a script either way) |
| WIN-58 | The app with a session | Restart Host… in the menu of its sign in the notification area; Cancel; again, and Restart Host | It is asked first. Cancelled, the host is the same and the session stays; agreed to, another host runs, the session is gone and a new shell starts | W (`TheHostIsStartedAgainFromTheNotificationArea`) |
| WIN-59 | The app started by what has a RedirectionGuard: an installer, or a session of a host that has it | The app starts its host | The host has none, so Codex, which is installed behind a junction, is found and starts. Before the fix it inherited the app's | W (`WhatStaysIsNotGuardedAsAnInstallerIs`) |
| WIN-60 | A question on screen, as before a session is ended | A click beside it | Nothing. Before the fix the app stopped with "bad function call" | W (`TheHostIsStartedAgainFromTheNotificationArea`) |
| WIN-61 | The window moved and sized, the app quit | It is opened again | It is where it was, and as large. Before the fix it came at a place of Windows' own | W (`TheHostIsStartedAgainFromTheNotificationArea`); maximized, by hand |
| WIN-62 | An event of an agent's hook that another program holds open, with a later one of the same session and one of another | The host reads the folder; the file is let go | The other session's is read at once, the two in their order once the first can be read, each once, also while it cannot be deleted | W (`AnEventThatCannotBeReadYetIsNotLost`) |
| WIN-63 | An agent done with its turn and asked to compact; one that just used a tool | Escape is typed; the session is ended within the 0.4 seconds | It is done as before, not compacting; nothing is told of the one that ended, and the host goes on | W (`work.test.mjs`) |
| WIN-64 | Paths with either slash, from the root of a drive, as `file:///C:/…` has them, and on another computer (`\\server\share`) | A device asks for the file | It is found with each; nothing of another computer is opened, unless the session's folder is there | W (`APathFindsItsFile`, `APathOfATerminalIsLookedForInItsPlaces`) |
| WIN-65 | A program that went to another folder than its shell; an agent npm starts through `cmd` | A file is asked for by a path relative to it | The folder is that of the program started last in the shells of the session | W (`files.test.mjs`, `TheProgramInFrontIsTheOneStartedLast`) |
| WIN-66 | A user whose folder has a space in its name | A device sends a picture | Its path has none. Only the user and Windows itself may open the file, and what else is in the folder stays | W (`PicturesAreKeptWhileTheirSessionRuns`, `files.test.mjs`) |
| WIN-67 | A host that died with a session | Another starts | The pictures of the one before are gone | W (`files.test.mjs`) |
| WIN-68 | A server on `::1` only, and nothing on `127.0.0.1` | A connection is made | At once, without the two seconds Windows asks a port again that refused | W (`AServerOnTheOtherLoopbackIsReached`) |
| WIN-69 | An agent done with its turn that compacts | The PC is kept awake only while agents work; its session is ended | It is kept awake, and ending is asked first | W (`AnAgentThatCompactsIsBusy`) |
| WIN-70 | A host that tells this app what only other devices ask for: a picture kept, bytes of a web page | It comes | Nothing is said of it, and what comes after is read | W (`AnotherWayIsUsedWhenAStrangerAnswersOne`) |
| WIN-33 | The build with AddressSanitizer | Every W test | None stops at memory used wrongly | W (`build.ps1 -Sanitize`) |

### The tests themselves

| ID | Input | Action or event | Expected response | Checked by |
|---|---|---|---|---|
| TEST-1 | A host and an app started by a test or a test script | A session starts through the login shell | Its `HOME` is the test's home folder: none of the startup files of the person running the tests is read. The hosts and apps get the test's home as `HOME`, `ZDOTDIR` and `CFFIXED_USER_HOME` | M |
| TEST-2 | The host's tests, run by a person who has `ZDOTDIR` set | A session's shell, or a command run through the login shell, is given its environment | Its `ZDOTDIR` is the tests' own empty folder, not theirs | H |
| TEST-3 | The host's tests, run by a person with a global git configuration | git is run in a session | It reads no global configuration (`GIT_CONFIG_GLOBAL=/dev/null`) | H |
| TEST-4 | The tests, or the host, run from a terminal; a helper command that was stopped | A command runs through the login shell; a stopped command is asked to end, and one reaches its timeout | The shell runs in a session of its own, with no terminal to reach for, so it is not stopped by one; a stopped command is let go on and ends, and is said to have timed out | H |
| TEST-6 | An interactive shell started by itself that stays the parent of the program it runs (`zsh -i -c "sleep 60; true"`) | Stopped | Over within five seconds, with nothing of its session left; before the fix it went on for the program's whole minute | H |
| TEST-7 | A shell started by itself that ends at the first request, waiting for a program that ignores being asked | Stopped | The program is killed three seconds on. Before the fix it was left running | H |
| TEST-9 (#203) | A Mac UI test over, all it started stopped | Any program of the build is still running with the test's state folder (a host the app started by itself on a proxy's port, the app, a helper) | It is named and ended, and the test fails. Before the fix `WaitingTests` stopped its `SlowProxy` before the app quit, and with `ALL_SHOTS` a host on the proxy's port outlived every run of it, unseen by `test-mac.sh` | M |
| TEST-10 (#207) | The host's tests, run from a session of the installed app: its hooks' file, its status line's, and the MCP server's key a host before 0.16.0 gave, of either build, in the test runner's environment | A session of a test's host starts | It has none of them: those names have its own host's values, or none. Before the fix the other build's two came through | H |
| TEST-11 (#207) | The Mac UI tests, with those variables and another of AgentTerm's in the test runner's environment | A test starts its host and its app, and a session in it | None of the three is given any of them. Before the fix `ownHome` passed every one on to the host and the app | M |
| TEST-12 (#309) | A run of UI tests by `test-mac.sh`, or a part of `test-both.sh` or `screenshots.sh`, in which every test skipped itself, one skipped itself for want of Accessibility, or none was run | The run ends with a status of 0 | The script fails, saying nothing was checked and why (`nothing_checked` in `scripts/lib/test-log.sh`). Before the fix `test-mac.sh` took "Executed 3 tests, with 3 tests skipped" for a pass, and the other two asked nothing | H |
| TEST-13 (#311) | Simulators with another one booted than "iPhone Air" | `test-ios.sh` or `test-both.sh` run with no simulator named, not from a terminal (by an agent, by another script) | It takes "iPhone Air", whose keychain it then resets, never the booted one (`choose_test_simulator` in `scripts/lib/simulator.sh`); a name given, or `SIMULATOR=`, is taken. Before the fix `test-both.sh` took the booted simulator | H |
| TEST-14 (#310) | The hosts `test-ios.sh`, `test-both.sh` and `screenshots.sh` start | Started | Each runs with the test's home as `HOME`, `--home` and its stand-in agents, and with `--no-account-usage`: none reads the sign-ins of the person running the tests or asks the agents' services. Before the fix both hosts of `test-ios.sh` could ask them, and the second ran in the real home | H |
| TEST-15 (#319) | `test-ios.sh` in a mode that runs one step (`PAGES=only`, `NOTE=only`, …) | The step's test ran none, or skipped itself; `NARROW=only` on an iPhone | The script fails, saying nothing was checked; `NARROW=only` is refused on a simulator that is not an iPad, before anything is built. Before the fix each said "passed", and `NARROW=only` on an iPhone, whose test returns at once, passed having checked nothing | H |
| TEST-16 (#261) | A command the host runs, or the user's status line, that ignores SIGTERM, or leaves a program behind that keeps its output open | Its time limit is reached | It and all it started are asked to end, killed a second later, and its output is read no longer: the call is over within its limit and a second and a half. Before the fix only the first process was signalled, and the output was read to its end: a call given half a second took 12. `ReviewSubTimeoutTests` | H |
| TEST-17 (#369) | A host whose login shell never ends its startup files | The host is asked to end (SIGTERM), or killed (SIGKILL) | Within 15 seconds none of the shell's processes is left; a command that ended by itself leaves nothing that watched over it. Before the fix they stayed as long as they ran. `CommandEndsWithHostTests` | H |
| SET-1 | The Mac app's Settings left on Privacy | Left for Sessions, opened again with ⌘, | It opens on General | M |
| SET-2 | A setting the host tidies (a blank model, an unknown agent; keep awake options; the display) | A client asks for what, once tidied, the host keeps already | The asker is told what the host keeps | H |
| SET-3 | Start at Login on | The launch agent is removed outside AgentTerm | Every client is told it is off, without asking | H |
| TEL-1 | A build with a reporting service, opened for the first time | An event and a problem before the screen is answered; the screen answered as it comes; again | Nothing is sent, of either kind; both kinds on, and sent from then | U |
| TEL-2 | The same | A switch of the screen turned off; Continue; the next launch; both turned off | Nothing sent or saved by the switch itself; that kind stays off; not asked again; answered all the same | U |
| TEL-3 | The Mac app, told to show the question though it has no service (`AGENTTERM_REPORTING_PREVIEW`), the onboarding turned off for the tests | Opened; its Reports step; usage statistics turned off; Next; Skip; Settings > Privacy; opened again | The onboarding all the same, its Reports step with both switches on; answered; crash reports on and usage statistics off; the onboarding not shown again | M |
| TEL-4 | A released build of each app, never opened before | Opened | The screen, in the same words on both; on the iPhone it cannot be swiped away | hand |
| TEL-5 (#212) | A build with no reporting service, both switches kept on; a build with one | Settings > Privacy, on both apps | With no service both show off, dimmed, with `TelemetryPreferences.Wording.unavailable` beside them, and what they keep stays; with one, nothing stops them. Before the fix they showed what they kept, under words that said nothing was sent "whatever these switches say". `TelemetryTests` (what stops them), `DependentSwitchTests` (what is shown) | H |
| TEL-6 | Pairing a phone | Begun, by each way; failed, for each reason; the link shared; Tailscale opened | Each counted under its name, with only a fixed word for the way or the reason. `TelemetryTests.testPairingIsCountedWithFixedWords` | H |
| TEL-7 | Every event the apps may send | Its name, its values | None has a name Firebase keeps for itself (it dropped every "session_start"); only fixed words. `TelemetryTests.testEventsCarryOnlyWordsFromAFixedSet` | H |
| TEL-8 | A build with a reporting service that knows where it was installed from | Before the first screen is answered; answered; usage statistics off | Not told; told; not told again. `TelemetryTests.testTheInstallSourceWaitsForTheAnswer` | H |

## What the tests found

Bugs that came to light while these tests were written, as a record of
what the layers are good for:

- Ending one session on the Mac (⌘W, End Session) did not ask first, though
  closing many tabs did and the iPhone always asks. It asks now (SES-10).
- The two main switches of Settings > General on the Mac had no name for
  VoiceOver: they were read as "checkbox" (AWAKE-2).

The review of 0.5.0 found these by reading the code. Each was then shown by
a test that failed, and fixed:

- Opening the app on another Mac did not start this Mac's host
  (REMOTE-18).
- This Mac's arrangement of tabs was sent to a host that had none
  (REMOTE-16).
- A title that was never ended had everything after it sent twice to a
  client that attached (SES-19), and an image too long to keep was sent in
  part and drawn as text (SES-20).
- A host started in another way, or one of a build run by hand, rewrote
  the launch agent (LOGIN-5). Another copy of the app itself still takes
  it when opened: telling that from an app that moved would mean looking
  at the path the launch agent names, which code scanning refuses.
- What an app sent while connecting again arrived before its hello, and
  the host closed the connection (SES-22).
- Each attach wrote out the whole screen again, most of a second for a
  long session, on the queue all of the host's work goes through (SES-21).

Found while #20 was built (0.6.0), each shown by a test that failed first:

- A host that was killed left the Mac app saying nothing: its sessions
  were gone and the window showed none (HOST-5). A Mac showing another Mac,
  and the iPhone, showed a list that had emptied (REMOTE-19, HOST-8).
- The app started its host again only the first time it was lost: after
  the second, it waited, then said the host did not answer (HOST-6).
- A host that could not start was tried twenty times and then reported
  with the connection's error, not the host's own reason (HOST-7).
- With the app closed, a host that was killed was not started again: the
  launch agent had no `KeepAlive`, and the iPhone could not reach the Mac
  until the app was opened (LOGIN-6).

Found while #20 was built, the third part, each shown by a test that
failed while the host reported nothing:

- A session's program that was killed closed its tab with nothing said
  (SES-23).
- A hold on sleep that macOS refused was not known to anyone (AWAKE-4).
- Usage the status line relay could not save left the usage band with
  its old figures, without a word (USE-5).

Found on CI in 0.6.0 (#32): SES-21 asked that a long session be written
out in less than 2 seconds, which held here and failed on a slower runner
(2.01 seconds). It now compares writing out a long session with writing
out a short one, and was seen to fail when each line was made to cost more
the more lines there are.

Found by running the real agents before 0.10.0 (#140):
the test's Codex opened its shell in the development build that was
running on the Mac, in another Codex session's folder. Codex 0.169 runs
its sessions through one app server, which starts their hooks
in the environment of the session that started it. No stand-in
had shown it: each started its hook itself. LINK-10 holds
how each real agent was then seen to start them, and LINK-11 runs the
real `agenttermd` under a program named `codex` that has no terminal.
Setting Codex up for the fix, in a home of the trial's own, showed that
Codex writes a table it adds above the comments its `config.toml` ends
with, inside the marks AgentTerm's hooks were between (#142, SETUP-8).

## What stays by hand

Some of this cannot be automated here, and is checked before a release:

- Anything that needs a second machine or a real phone: Tailscale between
  devices, the camera scanning a pairing code, a cellular link, Handoff.
- The Apple Watch's link to its iPhone and its complication (WATCH-2,
  WATCH-3): the simulators' own link does not work, and WATCH-4 goes round it.
- What macOS decides: permission prompts, sleep, starting the host at
  login, the menu bar icon after the window closes.
- Real input methods (VN-2, VN-3).
- The agents' own services (USE-3): the figures need a signed-in account.
- On the iPhone, what a slow link shows (LOAD-1, LOAD-2): the test that
  drives the app waits for it to be still, which a spinner never is. It
  was looked at once by capturing the simulator from outside.
- What the Mac's terminal draws: accessibility does not give its text.
  What a session holds is checked through the host instead.
- The real agents (AGENT-19, `AGENTTERM_REAL_AGENTS=1 scripts/test/test-mac.sh
  RealAgentsTests`): they are signed in in the user's home, and run the
  hooks of the development build in `dist/`. It is not
  run while Codex's shared app server runs (the test says so and is
  skipped): through it the test's Codex speaks to the AgentTerm the user
  has open, not to the test's (#140).
- Codex's shared app server itself (#140): tried with the real Codex in
  a `CODEX_HOME` of the trial's own, with a key that is nobody's, so
  that nothing of the user's Codex is read or changed. `agenttermd setup
  codex` of the build is run there (`docs/AGENT-CLIS.md`).
