# AgentTerm product spec

## Summary

AgentTerm is a native terminal for running coding agents on a Mac and steering
them from an iPhone. The Mac runs the agents in real pseudo terminals. The
iPhone is a remote control for those same terminals: it shows them, resizes
them to fit its screen and sends input.

AgentTerm is open source under the MIT license.

## Who it is for

Developers who run agent CLIs (Claude Code, Codex, Antigravity, Copilot CLI)
for long tasks and want to check on them, answer a prompt or start a new task
without sitting at the Mac.

## What should make it better than the alternatives

These three are the reasons to pick AgentTerm, and they take priority when
trading off scope:

1. **A beautiful, easy interface.** Nothing to configure before the first
   session. Starting an agent is one click. The layout is familiar.
2. **Pairing by QR code.** The iPhone scans a code shown by the Mac and is
   connected. No addresses, ports or keys to type.
3. **Vietnamese typing that just works.** Telex and VNI input, with any input
   method, must produce the right text in the shell and inside every agent,
   on the Mac and on the iPhone.

## Platforms

| Platform | Role | Minimum OS |
|---|---|---|
| macOS | Runs the sessions and shows them | macOS 14 |
| iPhone | Remote control for sessions on the Mac | iOS 17 |
| iPad | The iPhone app, laid out for the iPad's screen (#88) | iPadOS 17 |
| Apple Watch | Which agent waits, and its answer, through the iPhone | watchOS 10 |

iOS does not allow apps to start processes, so the iPhone never runs an agent
itself.

The iPad has what the iPhone has (principle 1): the same tabs and screens,
a session's terminal over the whole screen, one window. The lists (sessions,
Settings) keep a column's width in the middle of its screen; narrowed by
Split View or Stage Manager it is laid out as the iPhone is. What the app
says names the device it runs on.

## Features

### Sessions

- A session is one program running in a PTY on the Mac: an agent or a shell.
- Sessions belong to the host daemon, not to a window. Closing the app or
  losing the phone's connection does not stop them.
- Any number of clients can attach to a session and all see the same output.
- A client that attaches gets the session's screen as it is at that moment,
  also that of a full screen program, which does not have to draw again
  for it, and the 10,000 lines above it to scroll back through. All of it
  is laid out for the size the session has now. A terminal scrolls back
  20,000 lines, on the Mac and on the iPhone. A session of the Mac's window
  that was not looked at yet, or not for five minutes, takes little memory:
  only its last 500 lines are kept there, and its others come from the host
  when it is looked at. One with more lines than the host keeps, once
  looked at, keeps them all.
- The iPhone opens a session with its screen and the 500 lines above it.
  Scrolled to the top of those, a strip at the top says "Loading earlier
  lines…", the next 1,000 come, and the line that was in view stays in
  view. What it has is kept: going back to the session, or reconnecting,
  brings only what was written since. A session started on the iPhone
  comes whole. The Mac gets all of it.
- The iPhone's terminal is drawn on the GPU.
- **Files into a terminal** (Mac, #160): a file dropped on a terminal, or
  copied in the Finder and pasted, has its path typed into the session,
  quoted for the shell as Terminal.app does, as a paste, not submitted. A
  picture on the clipboard with no text, a screenshot say, is sent as
  Control V when ⌘V is pressed: an agent such as Claude Code then takes the
  clipboard's picture itself; nothing is saved. A session of another Mac
  takes neither, and says why: its agent would look on that Mac.

### Session names

- A session is named after what it is about: the title of the conversation
  its agent is having.
- Until the agent has saved a conversation the session keeps the agent's
  name ("Claude Code"), and it changes by itself once there is one. A shell
  keeps the shell's name.
- The name and the agent's icon are the same on the Mac (folder list and
  tabs) and on the iPhone.

### What the agent is doing

- Each agent's session shows whether its agent is working, waiting for
  permission, waiting for an answer, or done: a mark next to its name in
  the folder list and on its tab on the Mac, in the sessions list and the
  terminal's title on the iPhone. A folder's row says when one of its
  sessions waits.
- The state comes from what the agent says about itself, through
  AgentTerm's hooks in the agent's own configuration (see "The agents' hooks"),
  never from the screen. A state that is shown is true; where it is not
  known, nothing is shown.
- While it works, the session says what the agent is at, as far as it
  tells: running a command, editing files, reading files, searching, using
  the web, compacting its conversation, and how many subagents work for it.
  Never which command or file. It is in the sessions list and the terminal's
  title on the iPhone, and where the pointer rests on the mark on the Mac.
- A turn that ended early says why: the limit is reached, a sign-in is
  needed, or an error stopped it (Claude Code only), which is told as a
  notification too; or the user interrupted it, which is not.
- A shell has no state, unless an agent typed in it has the hooks. An
  agent that has just started has none until it says something. After
  Escape or Control C is typed to a working agent, its state is not known
  until the agent says more.
- Codex asks to review AgentTerm's hooks, in its `config.toml`, the first
  time it starts after they were added or changed (seen with Codex 0.169).
  Until its hooks first report, a Codex session says that its state shows
  once they run, and to choose "Trust all and continue" if Codex asks;
  told to go on without them, Codex shows no state.
- Antigravity does not say when it waits for permission. While it
  runs a tool, its state is not shown, and its session says why.

### When an agent is done or needs you

How both apps tell the user things without being asked was decided again
by the owner on 2026-11-19 (#66): two channels, each with its own
switch. Notifications tell events and are answered; the Live Activity shows
the host's state now (below). What waits or is done is marked in the list of
sessions; there is no list of past notices (the Inbox went in 0.16.0).

- **What is told:** an agent that asks permission, asks a question, or is
  done, once for each state it is in (one that asks something else is
  told again, one that keeps waiting is not); and a failure that stopped
  work: the host or a session's program stopped. Other failures (a push that could not be sent, the
  Mac not kept awake, usage not saved, the host not listening on its
  Tailscale address, #274) are banners only. The last is
  also said on the Mac's pairing sheet, and goes by itself once the host
  listens again.
- **Who is told: every device, and every one sounds**: the Mac and each
  paired iPhone or iPad, whether someone is at the Mac or not. The host
  makes each notice once for all of them. The session on an iPhone's or
  iPad's screen is not told there: it is seen there. On the Mac no session
  is left out, the one in front included (#180): being in front does not
  make it seen, something the user does there does (choosing it, typing
  into it, the notification).
- **When it is a notification** (#180; #234; the wait put back by the
  owner on 2026-11-23, #322): every notice floats over the Mac's
  window at once. An agent's notice (it asks, or is
  done) is a notification on the Mac and on every iPhone or iPad **10
  seconds later and at the same moment**, which the host says: through
  Apple to each one that is away, whether someone is at the Mac or not;
  one the user acted on meanwhile (answered it, opened its session, its
  agent went on) is never a notification. A failure that stopped work is
  one at once. What is handled or read afterwards on one device is taken
  back from the others. A host that starts again shows nothing twice.
- **How they sound** (#233, decided by the owner on 2026-11-22): every
  notification is of something that needs the user (an agent asks or is
  done, a part failed and stopped work), so each comes with sound
  (an agent's after its 10 seconds, #322), and is **time-sensitive** on the iPhone: shown during a Focus,
  as iOS lets the user allow for the app. An agent that stops asking
  brings no new notification: the earlier one is taken back.
- **Handled on one, gone from all**: answered, opened or dismissed (from
  the Mac's floating notice, from Notification Center) on one device, or its agent moving
  on, and the notification goes from every other device.
- **Read on one, read on all** (#180, replacing what #66 decided): a
  notice read on one device (its session opened, its
  notification tapped, answered or dismissed), or whose agent moved on
  (#321: answered in its session, asked something else, its session ended),
  is read on every device, and
  its notification goes from all of them. What is read while a device is
  not connected is said to the host once it is.
- **On the iPhone and the iPad**, iOS's own notification banner, also
  with the app open; the app draws none of its own. While the app is in
  the background or asleep, the released build is told through Apple's
  push service only, never also over its connection, so nothing shows
  twice (#190); back in front, what it was not told either way is shown
  then. "Notify
  me when the app is closed", on by default, under "Tell me when an agent is
  done or needs me". While that one is off it is dimmed and shows off,
  whatever it was set to, since nothing is shown while the app is closed
  either; what it was set to is kept, and shown again once notifications
  are turned on (#211). In a build with no push (a development build) it
  shows off and dimmed too, whatever it was set to, and its footnote says
  why (#212). The same while notifications are turned off for the app in
  the iPhone's Settings, read each time the app comes to the front: it
  shows off and dimmed, the footnote says so, and the Mac is no longer
  asked to tell this iPhone through Apple (#213). "Tell me when an agent
  is done or needs me" stays as it is set then: it also stands for the
  banner in the app, which still shows. What it says is encrypted on the Mac for that device
  alone; one that cannot be opened says "An agent needs you". A
  notification handled elsewhere while the app is asleep is taken back by
  a background push, which iOS limits and does not deliver to an app the
  user closed; what is left goes once the app is opened. (Removing it at
  once needs an entitlement of Apple's, which it declined: #237.) The
  switch's footnote says when it does not work and why: a development
  build has none, the Mac has no relay, notifications are not allowed,
  the relay could not be reached. At its first launch, once the question
  about reports is answered, the app's first screen asks only whether it
  may notify (Allow Notifications, Not Now), not an onboarding like the
  Mac's (#180). Not Now turns "Tell me when an agent is done or needs me"
  off, as Settings then shows, and iOS is not asked, not when the phone
  pairs either, until that switch is turned on again (#195, decided by the
  owner). iOS asks once: what wants to know meanwhile (pairing, then the
  pushes) waits for the user's answer, and is not told no while the
  question is still on screen (#200).
- **On the Mac**, a banner while the app is in front, which opens the
  session and floats over the window (below); and a macOS notification, with the app in front or not (#180),
  with Reply and the choices as on the iPhone: "Notify when an agent is
  done or needs you" in Settings > General, on by default. macOS is asked
  whether the app may notify in the onboarding's Permissions step, where
  Notifications is one of the permissions listed. The notice shows what the agent said on up to six lines; Show
  All opens it out.
- **The Mac's notice of an agent floats** (#225, decided by the owner on
  2026-11-22): it is drawn over the content of the window's middle, at
  its top, in the centre, 560 points wide at most, and takes no room: the
  terminal under it keeps its size and its text does not move when a
  notice shows or goes. It does not cover the toolbar or the list at the
  left, and what is around it can be clicked and typed
  into as before. Each notice is a card with what the agent said, **Show
  All**, **Open** and **Dismiss**; touching it opens its session.
  - One of an agent that is **done stays 10 seconds**, then goes by
    itself; its session stays marked, and no device is told it was seen. One of an agent that **waits** (a question, a permission)
    stays until it is answered, opened or dismissed. While the pointer is
    over a notice it does not go; its 10 seconds start again when the
    pointer leaves. One that goes by itself counts down the seconds it
    has left ("8s", a line along its foot that runs out); one that waits,
    or that the pointer is over, has no countdown (the owner's ask,
    2026-11-22).
  - **Several are stacked**, the newest on top, **10 at most**, one for a
    session. An eleventh takes the place of the oldest that does not
    wait; when all ten wait, of the oldest, whose session stays marked.
  - Handled, read or seen on another device, or its agent moving on, a
    notice goes from the stack as the banner did.
  - VoiceOver says a notice when it appears, and reaches its buttons.
  - **What stopped does not float**: the host that stopped, an older
    host, another copy's host, a port in use, a part that failed and the
    states of the connection stay banners fixed at the top, which take
    their room, until they are over or closed (principle 3).
- A notification for a question, or for a finished task, takes a short
  reply, written or dictated, sent as the next message; on the iPhone it
  asks for the phone to be unlocked first. A question's choices are
  buttons, the question alone its text. A choice is picked in the agent's
  own list of them, a reply that is none of them is given as the agent's
  "other" answer. One for a permission to run a shell command, from
  Claude Code or Codex, has **Allow** and **Deny**: this once, never
  "always", with the phone unlocked. Deny stops the agent's turn, as
  Escape does. They are offered only when the whole command is told (300
  characters and 8 lines at most, nothing hidden in it), and typed only
  while the agent's terminal shows that very command; if not, nothing is
  sent and the app says so. Any other permission (an edit, a tool, another
  agent) has no buttons: touching it opens the session. A reply that arrives after the agent moved on is dropped,
  and the app says so. A reply from a notification that came through
  Apple is sent once the app has reached the Mac, only while the agent
  still asks exactly that. Tapping a notification opens its session, on
  its Mac.
- What the agent said shows on the lock screen only where iOS shows
  previews there; by default it does not.
- **Failures** are said in a banner at the top of both apps until they
  are dismissed on some device; a one-off error is
  always said, in an alert, on both apps alike.
- **Ongoing states** are said in the same words and with the same buttons
  on both apps: connecting, not reachable (why, and what to do), another
  release on the Mac, a session's size set by another device ("Use This
  Size").
- **What an agent asks is answered in its notice** (#320), while it still
  asks. An iPhone notification offers Reply first, followed by the choices
  in the order the agent gave them.

### The widgets

Two widgets of the iPhone's home screen and lock screen (the owner's
decision, 2026-12-26):

- **Agents**: on the home screen a list (the owner's ask, 2026-12-27): each
  session that waits, works, or is done and not seen has one row, with its
  mark, its name and what it does, those that wait first; the small one leaves
  the words out where they do not fit. Where not all fit, the last line says
  how many more there are. On the lock screen, how many do what. Never what an
  agent said. Touching a row of the wide one opens that session; elsewhere it
  opens the session that waits. So it does when iOS had ended the app: as soon
  as the Mac has said its sessions.
- **Usage Limits**: each agent's main limits, in the words and with the bar
  of the band under its terminal, and when they reset. On the lock screen's
  round place, the limit nearest its end.

They show the Mac the app was last connected to. A widget reaches no Mac by
itself: it shows what the app last had, and always says from when. A limit
that started over since is said to be reset, not guessed. Forgetting the Mac
empties them.

### AgentTerm Pro

Bought in the iPhone's app (the owner's decision, 2026-12-26; what it holds
was settled again on 2026-12-27, after the relay and other parts went):
$4.99 a month, $29.99 a year, or $59.99 once.

- **Pro**: the Apple Watch, the widgets, Siri and Shortcuts with the button
  of Control Center, more than two computers, and the pages of a computer's
  web servers. Five of those open without Pro, and the app says how many are
  left (the owner's decision for 2.0, 2027-01-02); one that could not be
  opened is not counted.
- **Free**: pictures to an agent, reading Markdown and pictures of the
  computer, two computers (the owner's decision for 2.0, 2027-01-02; one
  until then), their terminals and folders, every way to connect, what
  the agents are doing, notifications with Allow and Deny, the Live
  Activity, Handoff, the filter of a Focus. The Mac's app is free, a second
  Mac in it included.

A computer paired while Pro was on stays paired and usable, and can be
paired again; only another one takes Pro. The offer comes up when something
of Pro is reached for, and from the button beside the + of Sessions, never
by itself. It
says what is in Pro, what stays free, each price and how it renews, and
restores a purchase. Without Pro a widget says so and opens the offer, and
Siri and the watch say it in words.

The button stays once Pro is bought (the owner's decision, 2026-12-28), and
Settings has nothing of Pro: it then opens the plan the account has, until
when, and the others to change to, with Manage Subscription for cancelling.
Monthly and yearly change into each other as the App Store does it, and the
plan says what comes next. Lifetime does not end a subscription, which is
said before it is bought and for as long as both are there; with Lifetime
there is nothing left to change to.

### Siri, Shortcuts and Control Center

Without opening the iPhone's app (the owner's decision, 2026-12-27):

- **Which agents are waiting**: Siri says which wait and what each wants, or
  that none does and how many work. In Shortcuts it gives the list.
- **Send to an agent**: an answer, or the next instruction for one that is
  done. The iPhone is unlocked first. A permission takes Allow or Deny and
  nothing else, and only where the whole command can be read; an agent at
  work takes nothing. What the agent has moved on from is not sent, and
  that is said.
- **Open an agent**, and **Open the waiting agent**: also a button for
  Control Center, the Lock Screen and the Action button (iOS 18). With none
  waiting it opens the list.

They ask the computer last used in the app, over the way it is reached, and
say plainly when it cannot be.

### The Apple Watch

The iPhone's app brings an app for the watch (the owner's decision,
2026-12-27). It lists the agents, first those that wait, with what each is
doing; one opens to what it asks, with Allow and Deny or its choices, or a
message spoken or written. There is no terminal. Everything goes through the
iPhone, which has to be in reach: watchOS gives an app no connection of the
kind the Mac's host speaks. When the iPhone or the Mac is not reached, the
watch says which.

A complication, for the watch face and the Smart Stack, shows how many
agents wait, or work. It shows what the iPhone last said: the iPhone tells
the watch while its app runs, and asks nothing while it sleeps. The Live
Activity has a layout of its own in the watch's Smart Stack.

### Handoff

The session on screen in one app is offered by the other, in the Mac's Dock
and in the iPhone's app switcher, when both devices are signed in to the
same iCloud account with Handoff on. Only which session it is passes between
them, never what it shows. The device it goes on to has to be paired with
that Mac, and says so when it is not.

### Notifications during a Focus

In the iPhone's Settings, each Focus can have AgentTerm's filter: about
everything, or only when an agent needs the user (a permission, a question,
or something that stopped). iOS holds the others back itself, those that
come while the app is closed too.

### The Live Activity

Decided by the owner on 2026-11-19 (#168): a channel of its own, which
shows the host's state now rather than events.

- While an agent works or waits, the iPhone's lock screen and Dynamic
  Island show it, **whether someone is at the Mac or not**: how many work,
  need permission, ask a question, are done and not seen, and how many
  sessions or hosts stopped; the names of the sessions that wait, never
  what an agent said. Touching it opens the app on the session that waits.
- It is kept true while the app is asleep by Apple's push for Live
  Activities, which the Mac sends through the relay of #66 on a path of its
  own, in the released build only: the counts and the names reach the
  relay and Apple in the clear, since iOS draws the activity from them.
  The Mac starts it while the app is asleep, once: what changes after
  that waits until the app is opened, rather than starting a second one
  (#194, decided by the owner on 2026-11-21); a burst of changes is one
  update, and it is sent again every 15 minutes while agents work; one
  that gets no update is shown as out of date. **One activity is kept
  between turns and only updated** (#180, decided by the owner on
  2026-11-20): when every agent is done it shows that, and is ended only
  once nothing has worked or waited for 15 minutes, leaving the last state,
  which stays true; an iPhone that was connected then and goes away later
  is sent the end when it goes (#192). A new turn within those 15 minutes updates it rather
  than starting another, whose start through Apple comes with an alert. Without push (a development
  build), it goes out of date ten minutes after the app last updated it.
- **How soon an update is shown** (#233, decided by the owner on
  2026-11-22): an update that changes what needs the user (an agent starts
  or stops asking, answered on the Mac or another device; one becomes
  done; a session or the host stopped) is sent to be shown at once; any
  other (agents working, how many, progress, a done one seen, the end) is
  delivered when iOS sees fit, so that the ones that matter keep within
  what iOS allows an app to show at once.
- **An iPhone is as its newest connection says** (#233): one that connected
  again (say, after it changed networks) while its earlier connection was
  never closed on the Mac is away as soon as the newest connection says
  its app went to the background, and is told through Apple, notifications
  and Live Activity alike.
- "Live Activity of your agents" in the iPhone's Settings turns it
  off, apart from notifications. While iOS has Live Activities turned off
  for the app (in the iPhone's Settings) the switch shows off and dimmed,
  whatever it was set to, and the section's footnote says why (#212);
  what it was set to is kept, and shown again once iOS allows them.

### The agents' hooks (#129)

AgentTerm starts an agent as the user would, with nothing of its own on
its command line: its hooks (what it is doing, notifications), and for
Claude Code the status line AgentTerm reads its usage from, are in the
agent's own configuration, at the user's scope, for every
folder. AgentTerm adds them only when the user asks, with each agent's own
commands, and takes them out the same way; outside AgentTerm they do
nothing (decided by the owner on 2026-11-17).

- **Settings > Agent Hooks** (Mac) lists each agent: whether it is installed
  on the Mac, what it has (Hooks, Status line for Claude Code,
  and for Codex whether the server its sessions share is off), asked of the
  agent itself, and whether its session running now was heard from;
  Install, Install for All, Remove. What does not work is said, in the
  agent's own words. Only AgentTerm on that Mac sets its agents up; another
  Mac shows them only.
- **The commands are shown.** Under each agent the pane shows what Install
  runs, to run in a terminal instead, with what it is for and Copy, and what
  takes it out: `'<AgentTerm>/agenttermd' setup claude` (or `codex`,
  `copilot`, `agy`, `all`; `--remove` takes that out; `setup status` says
  what each has). Claude Code's status line goes into its settings, the one
  the user had kept and run after AgentTerm's.
- **What a release before 0.16.0 left.** Those gave each agent an MCP server
  of AgentTerm's too, whose program is gone. An agent that still has it says
  so in its row, and Install and Remove take it out with the agent's own
  command (`mcp remove`); one of the user's own is left.
- How each takes its hooks, as tried with the versions in use: Claude Code
  and Copilot CLI, a plugin of a marketplace in AgentTerm's folder, which
  they install (`plugin marketplace add`, `plugin install`); Antigravity, a
  plugin installed from AgentTerm's folder; Codex, in its
  `config.toml`, each under a comment that says it is AgentTerm's, which it
  then asks to review (it takes hooks nowhere else). Claude Code has one
  status line: of the two builds, the one set up last has it, and runs the
  other's after its own. Taking AgentTerm's out of Codex's `config.toml`
  takes out its own lines and nothing else, whatever Codex wrote there
  since.
- **Codex's shared server.** Codex (0.169) runs its sessions through one
  background server they share, which starts each session's hooks
  as the session that started it: AgentTerm cannot tell one session
  from another through it. Install turns that off for all of Codex, with
  Codex's own command (`codex features disable daemon_auto_start`), which
  the row names before Install is pressed and shows among its commands; Remove turns it on again, unless
  it was off before. While such a server still runs, Codex goes on using
  it: the row says "Shared server on" and that Install stops it, Codex
  counts as not set up, and Install stops it with Codex's own command
  (`codex app-server daemon stop`, #153), shown among its commands. Tried
  with Codex 0.169.1: sessions started with it off do not use it and go
  on; one started through it before may stop, which the row says before
  Install is pressed. **Install for All** is at the top of the agents'
  list, in Settings and in the onboarding.
  A session that runs through the shared server all the same does not show
  its state: its mark says its hooks were not heard. It never speaks as another session.
- **The onboarding** (Mac) shows over the window each time the app opens
  while an agent installed on the Mac misses its hooks:
  Welcome, Folders (add the projects' folders), Permissions, Agent Hooks
  (the same rows, with Install for All), iPhone (pairing).
  Each step can be skipped; Don't Show This Again stops it; Settings >
  Agent Hooks shows it again.
- **Each agent's session** has a mark at the end of its usage band, on the
  Mac and the iPhone: its hooks connected, no response
  from them (none within 20 seconds of its first message), or waiting for the
  first. Touched, it says what to do, in the same words on both.
- **Outside AgentTerm**, an agent set up works as before: its hooks write
  nothing, and Claude Code's status line shows the user's own (an empty one
  for a user who had none, and Claude Code then hides some of its keyboard
  hints). Codex asks once to review the
  hooks, wherever it next starts.
- **An agent typed by hand in a shell** (`claude`, `codex`, `copilot`, `agy`
  at the prompt) is found from the program in front of the shell's
  terminal, as named when typed, and while it runs the shell is its
  session: its usage band and mark, its state and its notices when it has
  the hooks. Every
  session, a shell's too, has what they need to reach the host in its
  environment. When the shell is in front again, it is a shell again.

### Shells, and their settings

- A shell belongs to no agent: it is a session of its own, started in the
  folder picked, and goes on when any agent ends (the owner's decision,
  2026-12-27). An agent does not open, read or type into it.
- **Settings > Shell**, on the computer. Which program
  a new shell is (the login shell by default, or one of the Mac's shells, or
  any other program); a session that runs a command, an agent's, still starts
  through the login shell. What is run first in a shell the user opens, typed
  at the prompt with Return as the user would. How the terminals look:
  font, size, cursor (block, underline, bar, blinking or not) and how far
  back they scroll. The host keeps all but the looks, which are each
  device's own, the iPhone's too (the owner's decision, 2026-12-28).

### Usage

Under an agent's terminal, on the Mac and on the iPhone, a band shows the
few figures worth a glance: the model, how full the context is, and what the
account's main limits have left, each in a cell of its own with a small bar
(and, on the Mac, when it starts over). As many cells are shown as fit.
Clicking the band opens everything the agent's own usage screen shows.

The model's name is followed by how hard it thinks, in the agent's own word,
when the agent records it (#130): "Opus 5.5 · xhigh", "gpt-6-astra ·
medium". It follows a change made in the agent (`/effort`, its model menu).
Nothing is shown of a level that is not known. Claude Code says it to its
status line, Codex and Copilot CLI in their session files, Antigravity only
as the end of its model's id.

| Agent | What is shown, as `/usage` or `/status` shows it |
|---|---|
| Claude Code | Current session, current week (all models), current week per model, each as "% used" with its reset time. The plan, extra usage, and banked limit resets where Anthropic reports them (it does not to Claude Code's own sign-in on every account). Context with its share of the window |
| Codex | 5h limit and weekly limit, each as "% left" with its reset time. The plan, banked limit resets and when the first expires, credits. Context with its share of the window |
| Antigravity | Each group of models (Gemini, Claude and GPT, and any separate quota such as Gemini 4 Argon) with its weekly and five-hour limit, as "% left" with reset times. The plan. Context tokens |
| Copilot CLI | Premium requests left of the month's allowance, with the reset date. The plan. Context with its share of the window |

Every agent's band has the same cells in the same order: the model, the
context, then the limits, the short one before the week. A figure that is
not known yet shows as a dash. Before a session's first reply the model is
the one the agent's settings name (Codex, Antigravity) or the one it
reports (Claude Code); Copilot CLI names its model only after its first
reply.

A limit turns amber at 70% used and red at 90%. The session's figures update
every few seconds, the account's every five minutes while the agent has a
session, and on request.

Where the figures come from:

- **The account's limits** come from the agent's own service: Anthropic,
  ChatGPT, Google, GitHub. The request needs the agent's sign-in, which
  AgentTerm reads where the agent keeps it on this Mac (the login keychain for
  Claude Code and Antigravity, `~/.codex/auth.json` for Codex, `gh` for
  Copilot). It is used for that request, sent only to the service that
  issued it, never renewed, saved, logged or sent to an iPhone. When a
  sign-in has run out, the line says so and the agent renews it itself with
  its next message. `agenttermd --no-account-usage` turns all of this off.
- **The context** comes from what the agent records on this Mac. Claude
  Code also reports it, with its limits, to its status line: once Settings >
  Agent Hooks added AgentTerm's to its settings, which then runs the status
  line the user had set up, so theirs still shows. For someone without one,
  Claude Code hides some of its keyboard hints once any status line is set,
  which is Claude Code's doing.

These are the services' own endpoints for their own apps, not public APIs,
and may change without notice. A figure that cannot be read is left out
rather than guessed.

### Terminal size

- The terminal resizes to fit the device being used. Opening a session on the
  iPhone, coming back to it there after the phone was away, or typing in it
  there, gives the PTY the iPhone's size and the program redraws for it,
  without a button.
- A device that was using a session and goes (the phone put away, out of
  reach) leaves it at its size: the session is not handed back to the Mac
  until someone uses it there.
- A device that only shows a session never changes its size. The Mac app
  lists and shows every session, including the ones a phone is typing in; it
  takes a session's size only when the user types or clicks in it on the Mac
  or presses "Use This Window's Size".
- While another device is using a session, the Mac shows that device's
  terminal centered in a frame, like a preview of its screen, with a line
  above saying so. This is the same for shells and for agents.
- The other way round, while the Mac is using a session that is open on the
  iPhone, the iPhone shows the Mac's whole terminal scaled down to fit, with a
  line saying so and a "Fit This Screen" button that takes the session back.
- That line names who uses the session, in the same words on both apps
  (#120): "In use on MacBook Pro · 180×48", the Mac by its name, a device by
  the name it gives itself ("In use on Manh's iPad · 90×50"), so that a
  phone watching a session an iPad uses does not say it is used on the Mac.
  Beside it, and on the session's tab and row on the Mac, is that device's
  own icon (#157): an iPhone's, an iPad's, and none for a Mac. Each device
  says what it is when it pairs and when it connects; the paired devices'
  list shows each by its icon the same way, a Mac's and one that has not
  said yet with none.
- Handing a session back and forth redraws the program for the new size each
  time.
- What a terminal sends by itself (answers to the program's questions, focus
  changes, the pointer passing over the window) is not use of the session and
  never changes its size.
- On the iPhone, rotating the device, changing the font size and showing or
  hiding the keyboard all resize the terminal.

### Quick launch

- Buttons start Claude Code (`claude`), Codex (`codex`), Antigravity (`agy`),
  Copilot CLI (`copilot`) or a plain shell in the selected folder.
- AgentTerm detects which CLIs are installed. Detection uses the user's login
  shell so it matches what a terminal would find, and can be re-run without
  restarting. In the Mac's header, an agent that is not installed is there
  all the same, dimmed, by its symbol and a mark (#50): pressed, it says how
  to install it, with its maker's command for macOS, another way where its
  maker gives one, what it needs, and its maker's page. The command can be
  copied, or typed into a new shell on the Mac by **Install in a New Shell**,
  not run: the user reads it there and presses Return. AgentTerm runs no
  installer by itself. **Look Again** has the agents looked for again; once
  it is found, the sheet says so and starts it. Everywhere else, the menus,
  the empty folder's buttons and the iPhone, list the agents that are
  installed only. The buttons in the middle of an empty folder keep each
  label whole on one line: when they do not fit in one row, with the four
  agents, they go onto a second, centred as the
  first (#223).

### Speech

What is said becomes text in the session, and an agent's answer can be heard
(the owner's decisions, 2026-12-28).

- **Dictation** starts and ends with a microphone in the app: over the
  terminal on the Mac and on Windows, beside the message field on the
  iPhone. What is said is never sent by itself.
  - On the Mac, from macOS 26, there is no field to write in: what is heard
    shows in a card over the terminal and is put on the command line when
    the user is done, with the button, ⇧⌘D or Return. It is a second Return
    that sends it. Escape drops it; any other key ends it and is typed after
    it. Leaving the session or the app ends it too.
  - On the Mac and the iPhone the sound is turned into text on the device
    and never leaves it. The language is the device's own until another is
    picked in Settings > Dictation; it is downloaded from Apple the first time.
  - On Windows the microphone opens Windows' own voice typing (Windows+H),
    as the recognizer Windows gives to apps knows no Vietnamese. It writes
    at the cursor in the terminal, listens for the language of the keyboard,
    and sends the sound to Microsoft, which Settings > Speech says.
- **An agent's answer is read aloud** with the speaker over the terminal
  (⇧⌘R, Ctrl+Shift+R on Windows), once its turn is over; another press stops
  it. The device's own voices read it, in the language it is written in.
  The marks of Markdown are not said, and code is left out. With no voice
  for the language, the app says which one to add and where.
- **Read Answers Aloud**, in Settings > Read Aloud (on Windows, Speech), does so by itself for the
  session looked at. It is off until it is turned on, on each device by
  itself: it would speak in a room with others in it. Of the devices that
  show the session, only the one it is used from reads (the owner's decision,
  2026-12-28): a session driven from the iPhone is heard on the iPhone, one
  driven at the computer there. With nobody driving it, as after the iPhone
  was put away, none does. The speaker reads on whichever device it is
  pressed. Reading stops when the user answers, picks another session, or
  dictates.
- **Speaking Rate and Voice**, under it on the Mac and the iPhone (the
  owner's decision, 2026-12-28), hold for every answer read, by itself or
  with the speaker. The rate goes from slower to faster around the system's
  usual one. A voice is picked for each language, among those on the device;
  Automatic takes the best there is, as does a language whose voice was
  since removed. Play Sample reads an answer made up for it, in the language
  shown, as they are set, and stops it too. Picking a voice or a rate makes
  no sound by itself. Each device keeps its own.

### macOS window

A bar of places at the left edge, then two panes. The bar has the window's
places, as the iPhone has its tabs: **Sessions** at its top, **Settings**
(⌘,) at its foot. The place shown is marked; pressing it again hides its
list, and pressing it once more shows it. The launch buttons for the agents
are in the middle of the toolbar, followed by the pairing button, which is
filled so it stands out.

- **Left: the place's list.** In Sessions, the folders. In Settings, its
  panes; the pane picked takes the middle of the window, over the terminals,
  which keep running and come back as they were when Sessions is picked.
  Settings opens on General each time. Settings is not a window of its own.
- **The folders.** Project folders the user added, each with its sessions
  underneath, agents and shells at one level, in the order of their tabs. A
  session shows its agent's icon, or a shell's, and a
  name. The list belongs to the host, so the iPhone shows the same folders.
  Sessions started elsewhere are listed under "Other". A folder is dragged
  onto another to go before it, or moved up and down from its menu; a folder
  dragged in from the Finder is added. A session can be dragged the same way,
  which moves its tab.
- **Middle: terminal.** The tabs on show, under one strip. With nothing
  open, a launch screen for the selected folder. The strip holds a tab for
  each session of the project on show, **agents and shells alike, all at one
  level**: no tab holds others (the owner's decision, 2026-12-27).
  - **The tabs split** (the owner's request, 2026-11-21): the two buttons at
    the end of the strip show a tab on the right and one below the full
    width, the first not on show, or a new shell when none is left; the tab
    picked stays on the left. Any tab can be in any part, an agent or a
    shell. A part waiting for its new shell takes that one only, once it is
    in the strip: not one started elsewhere meanwhile (File > New Shell, the
    iPhone); the right and below can both wait, each for its own (#189). A
    launch the host refuses ends that part's wait alone, and the refusal is
    said. A tab picked that is not on show is shown in the part the keyboard
    is in; a tab's menu shows it on the left, on the right or below, and,
    while the window is split, a tab dragged onto a part is shown there; one
    already shown in another part changes places with it. A tab is never
    shown in two parts (#188): the left's moved to a part that was off leaves
    the left the first tab not on show, and with none the move is refused,
    the app saying why at once ("The left always shows a tab, and this
    project has none free to take this one's place. Open another agent or
    shell first."); one moved from the right or below to a part that was off
    leaves the part it was in turned off; the left's session ended with every
    other one on show, the right's (else the one below's) moves to the left.
    Turned off, a part's session keeps running and stays in the strip. Each
    project has its own split, kept when the app quits.
  - The parts are parted by a gutter lighter than them, with a grip in its
    middle, which is dragged. While more than one is shown, the part the
    keyboard is in is framed in the accent colour, its tab has a line under
    it, and a click in a part puts the keyboard there. An agent's usage is
    under its own terminal.
  - **Keys.** Command and a number (⌘1 to ⌘9) shows the tab in that place of
    the strip, ⌘⇧] and ⌘⇧[ the next and previous tab. ⌥⌘←, ⌥⌘→ and ⌥⌘↓
    (the View menu) put the keyboard on the left, on the right or below,
    where the window is split. ⌘W ends the session shown. On Windows they are
    the same with Control for Command, though a program in the terminal then
    does not get Ctrl+T, Ctrl+W, Ctrl+O, Ctrl+A and Ctrl+F.
  - **A tab's × ends its session, and that one alone.** Whatever would end a
    session at work asks first; a shell at its prompt and an agent that is
    done close at once (TABS-7). The tab's menu does the same, and closes the
    other tabs, or every tab, of its project.
- **Panes** (#69). The middle has one strip of tabs. A session is shown in
  one place only: the window is one device to the host, with one size for
  each session.
  - **Each project has its own**: the middle shows the project on show, with
    its tabs only. Picking a folder in the list shows its tabs as they were
    left, and the folder's row is the one marked, not the tab in front
    (#152). Picking a session there, or a notice, shows that session's
    project, with the session in front. Sessions started in no listed folder
    have their own too. What is in front is kept by the app on the Mac, for
    each Mac it shows and each project, and comes back when the window opens
    again; a tab that ended meanwhile is simply gone.
  - Tabs are arranged by hand: dragged onto another to go before it, or moved
    from the menu. A **pinned** tab stays first and is left open by the
    commands that close many tabs.

### What the app reports

A released build of either app can send two things to its developer
through Google's Firebase: crash reports, and usage statistics, counts of
which features are used, and how far pairing a phone got (the pairing screen
shown; the scanner opened; begun, by scan, pasted link or outside link;
failed, with one of a fixed set of reasons; the Mac app's link shared;
Tailscale opened; on the Mac, Pair a Device opened, and whether Tailscale was
ready, not installed, signed out or not connected). The Windows app reports the same as the Mac's, through
AgentTerm's relay to Google Analytics in Firebase's place. The iPhone app's say
whether it came from the App Store or is TestFlight's or App Review's. Never what a terminal shows, prompts, file names
or folders. At its first launch such a build asks it (#48), never in an
alert that could be taken for one of the system's, and never as a second
sheet over another (the owner's decision, 2026-11-21): on the Mac it is
the Reports step of the onboarding, which shows at once while it is not
answered, whatever else; on the iPhone it is the first part of the one
first screen, before whether the app may notify. It says what each kind
is, with a switch for each, both on; the step's Next (the Mac) or
Continue (the iPhone) answers it. Until it is answered nothing is sent, of
either kind, and an onboarding closed before it is asked again at the
next launch. Afterwards both switches are in Settings > Privacy on the
Mac and under Privacy in the iPhone's Settings tab, in the same words. A
build from source and AgentTerm Dev have no service to send to: they show
no screen and send nothing, and on both apps the two switches show off
and dimmed, whatever they were set to, with a line that says why (#212);
what they were set to is kept. The privacy policy says
all of what is sent.

### Keeping the Mac awake

A switch in the Mac's Settings and in its menu bar menu keeps the Mac from
going to sleep by itself while a session is open, so agents keep working and
the phone can still reach them. The host holds the hold on sleep, so it works with the window closed, and lets go
when the last session ends. Closing the lid still puts the Mac to sleep.
Off by default.

Four options go with it, in the same places, and like the switch they are
the host's, so a second Mac that shows this one has the same:

- **Turn off by itself** after 1, 2, 4 or 8 hours, counted from when it is
  switched on. When the time is up the switch goes off, and it is shown
  when that will be.
- **Keep the display on too.** Without it the display may turn off.
- **Only while the Mac is plugged in.** On battery the Mac sleeps as usual,
  and is kept awake again once power is back.
- **Only while an agent is working.** The Mac is kept awake while at least
  one agent is working (see "What the agent is doing"), and let go when
  none is: an agent that waits for the user, or is done, and a shell, hold
  nothing. Off by default; off, any open session keeps the Mac awake.

### Menu bar (Mac)

AgentTerm keeps an icon in the menu bar, and closing its window does not quit
it: the window and the Dock icon go, the menu bar icon stays. Its menu opens
the window again, lists the running sessions (picking one opens it), starts
an agent or a shell, switches Keep Computer Awake, opens pairing
and Settings, restarts the host, and quits. Quit is there and ⌘Q.

**Restart Host…** is in that menu, and in the one of the app's sign in
Windows' notification area. It opens the window and asks first, with how
many sessions end, then stops the host that is running and starts the app's
own. While another computer is on screen it cannot be picked: that one's host
is restarted there.

Settings > General also links to the project's page on bitfaring.com and to
the source on GitHub; the iPhone has the same two links in its Settings tab.

A Mac showing another Mac has that one's **Shell** and **Agent Hooks** in
its Settings (#155) and sets its agents up the same way. Permissions stay on
the Mac itself.

The setting "Keep AgentTerm in the menu bar when its window is closed", in
Settings (⌘,), is on by default. With it off there is no icon, and closing
the window quits the app. Sessions keep running either way, since the host
that holds them is a separate program.

### What agents may ask macOS for

macOS holds a terminal responsible for everything run inside it. An agent
that drives another app, takes a screenshot or reads a protected folder is
asking as AgentTerm, so AgentTerm has to be able to ask.

- **Asked by macOS when first used.** The app declares, with a sentence
  macOS shows the user, everything a program in a session may ask for:
  controlling other apps, camera, microphone, speech recognition, the Mac's
  audio, keyboard monitoring, Bluetooth, the local network, contacts,
  calendars, reminders, photos, the media library, location, and the Desktop,
  Documents, Downloads, removable, network and cloud storage folders. Without
  the declaration macOS refuses without asking. The released app carries the
  matching hardened runtime entitlements.
- **Never asked.** Settings (⌘,) > **Permissions** lists the ones agents
  rely on, says what each is for and whether it is allowed, and has a button
  that asks macOS for it or opens the right pane of System Settings:

| Permission | Used for |
|---|---|
| System & App Protection Override (Accessibility before macOS 27, Device Control and Data Access until 27.3) | Clicking, typing and reading the screen in other apps: computer use in Claude Code and Codex, Antigravity's browser agent. macOS 27.3 gives it for the entire Mac or for single apps, each Always or Ask First, and the pane says "Some apps" for the second |
| Screen & System Audio Recording | Screenshots, which is how an agent sees an app or a page |
| Automation | Scripting another app, Chrome for one. Asked once per app |
| Full Disk Access | Folders macOS protects, such as Mail or other apps' data. Rarely needed |
| Files & Folders (listed since macOS 27.3) | Single protected folders, such as Desktop or Documents, without the rest of the disk. Asked once per folder |
| Microphone | AgentTerm's own dictation, and that of Claude Code and Antigravity |
| Camera | Only for a program that uses it |

Each is named as the macOS in use names it. Changes to the first two and to
Full Disk Access apply to sessions started after the app is reopened. A development build is a different app to macOS
and is asked separately.

### A host from another copy of the app

The host outlives the app, so a newly installed version can find the host of
an older one still running on its port, and would use it without a word. The
Mac app checks which program is the host. When it is not the one the app
ships with, a banner says so, with the other host's path, and offers **Use
This App's Host…**: the other host is stopped, after asking since its
sessions end with it, and the app's own is started.

Until then the app works with the host it found, and sends it nothing a
host of that release does not have (#214): what is new since is simply not
done, and the banner about the host is what says so. The app never
replaces the host by itself, since its sessions would end without the user
being asked. A notice that said the host was from an older release goes by
itself once a host of the app's own release answers.

Another copy's host is a program named `agenttermd`. When what listens on
the port is any other program (a proxy in front of the host, say), the
banner says instead that the port is in use by that program, by its name,
and that it is not an AgentTerm host (#204). Nothing offers to stop it: the
app never stops a program that is not an AgentTerm host, not even through
Restart Host.

### A host that stopped

A host that stops without being asked to (killed, by macOS or by another
program, or crashed) takes its sessions with it. When the next host
starts, every app is told so, also one that connects later, until the user
has dismissed it on one device:

- The Mac app starts its host again by itself, and a banner says that the
  host stopped unexpectedly, when, which sessions ended with it, and that
  it was started again.
- On the iPhone, and on a Mac showing another Mac, the same in words: "The
  host on <Mac> stopped unexpectedly … and was started again", with the
  sessions that ended, rather than a list that emptied.
- With the app closed, the host started at login (Start at Login on) is
  started again by macOS (launchd) when it is killed or crashes, so the
  iPhone still reaches the Mac; the next app to connect is told what
  ended. With Start at Login off and the app closed, nothing starts it
  again.
- A host that dies three times within sixty seconds is not started again
  by itself, by the app or by launchd: the Mac app says that it keeps
  stopping, how the last one ended when it knows, and offers Try Again.
- A host the app starts that cannot start (its port is taken, for one)
  is said so at once, with the host's own words why, and Try Again.
- While the Mac app is not connected to its host, or to the other Mac's,
  a session asked for (File > New Shell or New <agent>, the menu bar's) is not started, and the
  window's notice says at once why and what to do
  (`StateWords.notStarted`, #202); nothing waits to start later. A Shells
  tab's part is not on screen then, since the window shows why it is not
  connected in place of the tabs.
- On the iPhone, Send in a terminal while its Mac is not connected keeps
  the message in the field and says under it why it was not sent
  (`ComposeWords.notConnected`). Keys typed then, in the terminal or on the
  key bar, are dropped, not kept to reach the agent later and out of turn,
  and that is said once each time the connection is lost
  (`ComposeWords.keysNotSent`); the Mac app does the same for a terminal of
  another Mac, or of its own host, while it is not connected (#280).

A stop that was asked for (Restart Host, replacing another copy's host,
logging out) is not reported.

### What the two apps share

The Mac and the iPhone offer the same things wherever the device allows:
folders (add, remove, reorder), sessions (start, end), the terminal with its
font, size, cursor and scrolling back, each device's own. A computer's own
settings (starting at login, keeping it awake, the program of new shells,
the agents' hooks) are changed on the computer (the owner's decision,
2027-01-02).

They differ where the device does:

- The order of the sessions and their pins are each side's own (the owner's
  decision for 2.0, 2027-01-02; before, the host kept one for all). The
  iPhone begins with the order of the computer's tabs, and keeps its own from
  then on, for each computer; a new session comes last. The host still keeps
  the order of the tabs for the computer's own windows.
- The iPhone starts an agent in any folder through its folder picker. The Mac
  adds the folder to its list first.
- Pairing is one sided: the Mac shows codes and manages devices, the iPhone
  scans and manages Macs.
- "Show in Finder" is on the Mac only. The key bar and the compose field are
  on the iPhone only.
- The Mac's tab of the user's shells is arranged with the agents' tabs but
  belongs to its window; the iPhone leaves it alone.

### Pairing and remote access

- The Mac shows one QR code containing every name or address it is reached by
  now, with the way each belongs to (below), the port and a pairing code. The iPhone scans it and is paired. The same information can
  be copied from the Mac as a link and pasted into the iPhone app, or opened
  on the iPhone, for when scanning is not possible.
- A pairing code works once and for five minutes, and stops working when the
  pairing screen closes. The screen counts down, replaces a code that ran
  out, and can make a new one on demand. A code that leaked after it was used
  or after the screen closed is worth nothing.
- Pairing gives the iPhone a token of its own, kept in its Keychain. The Mac
  lists the paired devices, with when each last connected, and can remove
  one, asked first; the iPhone removes none. A removed device is
  disconnected at once and has to pair again.
- Nobody chooses how the devices reach each other (the owner's decision,
  2026-12-27): AgentTerm finds the way. There are two:

  | Way | Reaches | Needs |
  |---|---|---|
  | **Local Network** | On the same Wi-Fi or wired network | Nothing else |
  | **Tailscale** | From anywhere | Tailscale on both, signed in to the same account |

- Both are on from the start (the owner's decision, 2026-12-27), so that
  pairing needs no setting up; Tailscale is listened on once its
  app is on the Mac. Only a device with a code, or a paired one, gets an
  answer. Each has a switch on the Mac's pairing screen; turning one off stops
  listening there and disconnects the devices that came by it at once, and it
  stays off.
- A device tries the ways in the order above and takes the first that proves
  to be the paired Mac: the local network at home, Tailscale when that
  does not answer. The first has a second's head start. A connection
  that works is kept; when it is lost, the ways are tried again. While it is
  connected the Mac tells it where else it is reached, now and whenever that
  changes, so a device paired at home knows the way from elsewhere. The
  iPhone says beside each computer's name which way is in use.
- Only the way that is taken is told who the device is. Another machine at
  the Mac's name on some network gets a greeting it cannot answer, and does
  not keep the device from the Mac.
- What goes between a device and the Mac is encrypted from one to the other
  by AgentTerm itself, whatever the way. On the local network
  nothing is said without it; over Tailscale, which encrypts by itself, a
  device and a Mac of an earlier release still work together. There is no
  server of AgentTerm's between them: the one relay is that of the iPhone's
  notifications through Apple, which passes on what it cannot read (When an
  agent is done or needs you).
- The code is there as soon as the screen opens, with nothing to choose.
  Next to it is what the other device needs; under it each way, with where it
  reaches this Mac or what is missing (not installed, not signed in, not
  connected, no network), a button that gets or opens its app, and its switch.
  With no way on and ready there is no code, and it says so; the code comes
  by itself once there is one.
- What does not fit on the Mac's screen scrolls, between the title and Done.
- When a Mac does not answer, both apps say by which ways it was tried and
  what to look at for each.
- A Mac reached over the local network that does not know the device
  is said to, and is not forgotten by itself: on a network with others,
  another device could have answered in its place.
- The iPhone's pairing screen, the one it opens on while no Mac is paired,
  says first what is needed: a Mac with macOS 14 or later, and nothing else
  on the same network. Then three steps, each with what helps do it: install
  AgentTerm on the Mac (the project page's link, sent through the share sheet
  or copied, so it can be opened on the Mac); choose Pair Device on the Mac,
  with Tailscale in the App Store to reach it from
  elsewhere too; scan the code.

### iPhone app

The app opens on **Sessions**, the sessions of every computer it is paired
with (the owner's decision for 2.0, 2027-01-02: before, it opened on a list
of computers and showed one at a time). It is connected to all of them at
once while it is in front.

A host runs on a Mac or on a PC with Windows, and does not say which: the app
names it, or says "computer", never "Mac", as the Windows app does and the Mac
app does of another computer.

- **Needs you** is at the top: the agents that wait, whichever computer they
  run on, with what each asks. A command that can be read whole is allowed
  or denied there, without opening its session, as from a notification;
  everything else opens the session to be answered. What waits is listed
  there only, not under its computer as well.
- Then a section for each computer, in the order they were paired: its name,
  how it is reached or that it is not, and its sessions, agents and shells
  at one level, in this iPhone's own order, each with what its
  agent does and the folder it runs in. A session is pinned, moved up or
  down and ended from its menu, or dragged onto another of the same
  computer.
- With two computers or more, a row over the list shows one of them alone,
  or all.
- A computer out of reach says so under its own name: when it was last
  seen, why, and what to look at, with Try Again. Nothing of the others
  waits for it, and no alert comes up. While a dropped connection is only
  being mended its sessions stay listed. It is tried again by itself, less
  often the longer it does not answer (30 seconds at most), and at once
  when the app comes back to the front.
- With nothing running anywhere, the list offers what can be started, in the
  folder of the last start.
- The **+** starts a session: on which computer, in which folder, and which
  agent or a shell. It begins with what was started last. The folders are
  those of the computer's list, put in order and taken off it from their
  menu; **Another Folder…** browses the computer's folders, starting at home,
  and can add one to the list.
- The button beside the + is AgentTerm Pro's.

**Settings**, the other tab, has the parts of this iPhone, each a screen of
its own: Notifications, Terminal, Key Bar, Saved Prompts, Dictation, Read
Aloud, App Lock, Privacy. Then the paired computers, and pairing another: each opens to how it is reached, how
many sessions and which agents it has, looking for its agents again, and
forgetting it, which leaves the others paired. A computer's own settings are
changed in AgentTerm there.

Pairing another computer leaves those that are paired connected and on
screen. The Live Activity, the widgets, Siri and the watch are of the
computer last used: the one whose session was last opened, or that was
paired last.

- Full terminal for a session, sized to the screen.
- Over the terminal its name, and under it the computer and what the agent
  does. While the keyboard is up the usage band goes, so that the terminal
  has its room, and that line also says what is left of the limit nearest
  its end ("Week 62% left").
- A key bar above the keyboard for keys a phone keyboard lacks: Esc, Tab,
  Shift+Tab, Ctrl, arrows, and Enter. Settings > Key Bar puts them in
  another order, takes some out, and adds others: those offered, or any
  letter with Control or Option. Reset brings back the 13 it comes with. The
  bar is this iPhone's own, the same for every computer.
- A compose field for writing a prompt with the normal iOS keyboard,
  autocorrect and input methods, sent to the terminal in one go.
- **Pictures** go to an agent with a message (2.0): from the photo library,
  the camera or the pasteboard, five at most, by the **+** beside the field.
  They wait over the field, each with a way to take it out, until Send. An
  agent's session has this, a shell's does not.
  - The iPhone makes each no larger than 2048 pixels and draws it anew, so
    that nothing the camera wrote with it, the place above all, is sent. It
    asks for no leave to see the photo library: iOS gives it those picked.
  - The computer keeps it in a file of AgentTerm's own until the session
    ends, and the agent is given the file's path, as of a file dropped on
    its terminal.
  - What cannot be sent stays in the field, and says why.
- **Files** of the computer are read by touching their path in the terminal
  (2.0): Markdown, as GitHub shows it with the pictures beside it, and
  pictures. A link in it to another such file opens that one. Nothing is
  changed there, and nothing is kept on the iPhone. Nothing in a file runs,
  and a picture on the web is named, not loaded, as loading it would tell its
  server. A file that is not there, is of another kind, or is larger than
  2 MB (a picture: 20 MB) says so.
- **Web pages** of the computer open by touching an address of its own, such
  as `http://localhost:3000`, in the terminal (2.0): the page an agent builds,
  with its reloading by itself, over the connection the iPhone has to the
  computer. There is no public address, only that computer's own ports can be
  reached and no other machine, and only while the page is open. Any other
  address opens in the iPhone's browser. What a page keeps (signing in) is
  kept apart for each computer, and goes when the computer is forgotten.
- With a computer whose AgentTerm is older, all three say to update it.
- The **+** beside the field also has the **saved prompts** and the **recent
  prompts** (2.0). One that is picked goes in the field, after what is
  written there, and nothing is sent until Send; it does the same in the
  field of an answer.
  - A saved prompt has a text, and a name if it was given one: without, it
    is called by its first line. They are added, changed, put in order and
    deleted there and in Settings > Saved Prompts.
  - Recent prompts are the last 50 that were sent from the field to an
    agent, the newest first, each once. They are deleted one by one or all
    together, and saved by holding one. What is sent to a shell is never
    among them, as it may be a password a program asked for, nor is an
    answer.
  - Both are for every computer and stay on this iPhone, protected as the
    drafts are: in no backup, no report and no log.
- Dictation, on iOS 26 or later (the owner's decision, 2026-12-28): the
  microphone beside the field writes what is said into it, after what is
  there, as it is heard. Nothing is sent by itself: it is read, put right if
  it has to be, and sent with Send. It listens for the iPhone's own language,
  or the one picked in Settings > Dictation (the owner's decision,
  2026-12-28). The sound is turned into text on the iPhone and never leaves it; a language is
  downloaded from Apple the first time. An older iOS has no button, as some
  languages would need the sound sent to Apple there. It stops at another
  tap, at Send, when the field is typed in, and when the terminal or the app
  is left.
- The prompt and the answer to what the agent asks are two texts (#232,
  the owner's decision, 2026-11-22). While the agent asks something (a
  question or a permission), an "Answer the Agent" button is over the
  field, also with nothing written. It opens the place to answer: what the
  agent asks, shortened, its choices as buttons where it has some (a
  shell command's Allow and Deny; another permission's are only in the
  terminal, which says so), and a field of
  its own for an answer in the user's words; "Back to Your Prompt" goes
  back. Each keeps its text while the other is shown; the prompt's is kept
  as before, the answer's for that session and that question only. While
  the agent asks, Send in the prompt does not send, or the agent would take
  the prompt as its answer: it says so (`ComposeWords.held`), and the
  prompt keeps its text. An answer goes with the state it answers, as a
  notification's reply does, so the host types it only while the agent
  still asks that, and otherwise says that the agent has moved on. Once the
  agent no longer asks, the place to answer goes and the prompt is shown
  again, as it was.
- Font and text size can be changed, which changes how many columns fit.
- When the connection drops, the app reconnects on its own and returns to the
  session that was open.

#### App Lock

Settings > App Lock has the app ask for Face ID (Touch ID, where that is
what the device has) each time it is opened, and the passcode when that does
not do. It is off until it is turned on, free, and turning it on or off asks
as well. It is for the iPhone that is unlocked and in another's hand.

- The app is locked once it has left the screen, at once. Nothing of it is
  seen until it is unlocked, sheets and alerts included, nor in the app
  switcher.
- It asks by itself once each time it is opened; refused, it waits for
  Unlock.
- Without a passcode on the iPhone it cannot be turned on, and says why. A
  passcode taken away later leaves the app locked, and it says to set one.
- It stays connected behind the lock, and what the agents do is told as
  before.

What can be done without opening the app, while it is on:

| | With App Lock on |
|---|---|
| Notifications, widgets, the Live Activity | Shown as before. iOS's own Show Previews says what a notification shows on a locked iPhone |
| Allow, Deny, a choice or a reply in a notification | Opens the app, which asks, and then sends it. One given where the app does not come up waits, and a notification says that it was not sent yet |
| Send to an agent, by Siri or Shortcuts | Not sent, and says to open the app and unlock it. Which agents wait is still told |
| A widget, a link, Open an agent, Handoff to this iPhone | Opens the app at it, behind the lock |
| Handoff from this iPhone | Not offered while the app is locked |
| The Apple Watch | As before: it locks itself when it is taken off |

## Vietnamese input requirements

- The host forces a UTF-8 locale for every session.
- Input bytes travel unchanged from the client to the PTY.
- macOS: composition with the built-in Telex and VNI input methods shows the
  text being composed at the cursor and commits the final text only. A
  Vietnamese word has no line under it while it is composed, as it has no
  choice of what it becomes; Japanese and Chinese keep theirs.
  Third-party tools that retype text with backspaces (EVKey, OpenKey,
  GoTiengViet) must also give the right result.
- iPhone: the compose field is the default way to type prose, so composition
  never happens inside the terminal emulator.
- Each release is checked against a matrix: {built-in Telex, built-in VNI,
  EVKey or OpenKey} × {zsh, Claude Code, Codex, Antigravity, Copilot CLI}.

## Out of scope

- Running agents on the iPhone or on a server AgentTerm hosts.
- A server of AgentTerm's own between the devices.
- Git, a file browser or editor, a web browser beyond what is touched in a
  terminal on the iPhone, an agent's past
  conversations, schedules, and tools of its own for the agents: all were
  there until 0.15 and were taken out in 0.16.0 (the owner's decision,
  2026-12-26), so that the app does one thing, controlling agents from
  anywhere.
- Windows and Linux hosts.

## Planned work

What is planned is kept in the
[issues](https://github.com/Bitfaring/AgentTerm/issues), not in this file.
