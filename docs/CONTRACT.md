# The contract between a host and its clients

What a program has to do to be an AgentTerm client or an AgentTerm host, in any language and on any system. It is
written so that a new one (Android, Linux, a browser) can be made from this file and the samples beside it, without
reading the Swift or the C++.

Protocol version: **48**

- [What is on the wire](#transport), then [the messages](#messages-from-a-client) and [their types](#types)
- [What a client must do](#what-a-client-must-do), [what a host must do](#what-a-host-must-do)
- [What may differ](#what-may-differ): how two releases, or two systems, get along
- [Making a new one](#making-a-new-one): the order to build it in, and how to check it

Samples a program can test itself against are in `docs/contract/`:

| File | Holds |
|---|---|
| `messages.json` | Every message, with every field said at least once |
| `channel.json` | A whole encrypted connection with fixed keys, byte for byte |
| `bytes.json` | Binary frames, pairing links and state digests |
| `push.json` | A notice sealed for Apple's push service |

`ContractTests` fails when the code and this contract part ways: a message, a field or a byte that changed, or a
message with no row below. Why things are as they are is in [DESIGN.md](DESIGN.md); what the apps show is in
[SPEC.md](SPEC.md).

## The two roles

- A **host** runs on the computer the work is on. It owns the terminals (PTYs), keeps each one's screen, knows the
  agents, and holds everything clients share: folders, tab order, settings, notices.
- A **client** shows a host's sessions and sends what the user types. It keeps no truth of its own: what it shows is
  what the host last said.

One host has many clients at once. The app on the same computer is a client too, only with more rights: it signs in
with the host's **local token** over loopback. Every other client is a **device**, which was paired and has a token
of its own.

There is no server in between, and no account. Only pushes to a sleeping iPhone pass through a relay
([Push](#push)).

## Transport

WebSocket (RFC 6455) over TCP, plain `ws://`, path `/`. Port 7717 for a released build, 7718 for a development one.

| | |
|---|---|
| Text frame | One JSON message |
| Binary frame | Terminal bytes, or a piece of a large message |
| Largest frame | 4 MB (4 × 1024 × 1024). A larger one closes the connection |
| Ping | Each side answers WebSocket pings. A client pings a host that has been quiet |

### Ways

A host listens on loopback, and on each way the user left on:

| Way | Addresses | Without the encrypted channel |
|---|---|---|
| `local` | The computer's private addresses (RFC 1918), never a public one | Refused, by both sides |
| `tailscale` | The computer's Tailscale address (100.64.0.0/10) | Accepted, for hosts and devices before protocol 46 |
| Loopback | `127.0.0.1` | Always without: the app and its host on one computer |

A new client or host uses the channel on every way but loopback.

### Binary frames

One byte kind, four bytes number (big endian), then the payload.

| Kind | Sent by | Number | Payload |
|---|---|---|---|
| 0 output | Host | Session | What the program wrote, raw |
| 1 input | Client | Session | What the user typed, raw |
| 2 piece | Either | Message | A part of a large JSON message |
| 3 last piece | Either | Message | Its end: the message can be read |
| 4 tunnel | Either | Connection, `tunnelOpen`'s | Its bytes, raw, at most 32 KB a frame |

A JSON message over 256 KB (262,144 bytes) is sent as pieces, each frame at most that long with its header. The
sender numbers its large messages; the pieces of one follow each other, though other frames may come between. A host
joins at most 64 MB from a client, and answers a larger one with `error` `message too large`.

A frame of a kind that is not known, or shorter than its header, is left without a word.

### JSON

A message is an object with **one key**, its name. The value is always an object, empty when there are no fields:

```json
{"list":{}}
{"attach":{"session":3,"size":{"cols":80,"rows":24}}}
```

- A value the tables below give as `_0` has no name of its own in the code, and its key is literally `_0`:
  `{"folders":{"_0":["/Users/me/app"]}}`.
- A choice with values of its own (`AgentState`, `PushState`, a notice's `kind`) is written the same way:
  `{"done":{"said":"Done."}}`, `{"on":{}}`. A choice without is text: `"iphone"`.
- `?` marks a field that may be missing. `null` means the same. Leave it out when writing.
- A date is a number: seconds since 1970, with a fraction. Bytes are base64.
- A number that is infinite or not a number is written as text: `"Infinity"`, `"-Infinity"`, `"NaN"`.
- A session's number, and those of requests and notices, start over or go on as the host likes. Never count on order.

## The encrypted channel

Noise `NNpsk0` over X25519, ChaCha20-Poly1305 and SHA-256: `Noise_NNpsk0_25519_ChaChaPoly_SHA256`
([noiseprotocol.org](https://noiseprotocol.org/noise.html), revision 34). Any Noise library does it. The device is
the initiator.

**The key.** Both sides make it from a secret they already have: the pairing code while pairing, the device's token
afterwards. With `H` for SHA-256 and `+` for joining bytes:

```
secret    = H(code or token, as UTF-8)
sharedKey = H("agentterm channel key" + secret)      the 32-byte psk
keyID     = first 16 bytes of H("agentterm channel id" + sharedKey)
prologue  = "ATS1" + keyID
```

A host keeps only `H(token)`, which is `secret`, so it can make the key of each device without having its token.

**The handshake**, in binary frames:

1. Device: `"ATS1" + keyID + <Noise's first message>`, with an empty payload.
2. Host: `<Noise's second message>`, with an empty payload. Or the single byte `00` when it has no such key: the code
   ran out, or the device was removed. It then closes.

**After it** every message, text or binary, is sealed and sent as one or more binary frames. Each is one Noise message
(at most 65,535 bytes with its tag) whose plaintext is one byte of flags, then data:

| Bit | Means |
|---|---|
| 1 | The message is text (JSON); otherwise it is a binary frame as above |
| 2 | More of this message follows |

The pieces of one message are joined before it is read, up to 4 MB. One that does not open (changed, repeated, out of
order) ends the connection.

**Rules**

- The token or the code is said again inside the channel, by `hello` or `pair`. The key says who is talking, not what
  they may do.
- Once there is a channel, a text frame in the open closes the connection.
- The byte `00` is not authenticated: anyone on the network can send it. A device tells the user; it never forgets
  the host for it.
- A device waits 3 seconds for the answer. On `local` it then gives up.

## Pairing

1. The host's own app asks for a code (`createPairingCode`) and shows it as a link, in a QR code and as text.
2. The device opens the link, asks the user first when the link came from outside the app, and connects with the code
   as the channel's secret.
3. It sends `pair`. The host answers `paired` with the device's number and token, then goes on as after a `hello`.
4. The device keeps the token in the system's safe store (Keychain, Credential Manager, Keystore) and uses `hello`
   from then on.

```
agentterm://pair?host=<name or address>&port=<port>&code=<code>&name=<computer>&way=<way>&also=<way>:<name or address>
```

The scheme is `agentterm`, or `agentterm-dev` for a development build; a client reads both. `way` is left out for
Tailscale. `also` comes once for each other way. A link whose `way` is not known is refused; an `also` that is not
known is left out.

| Secret | Kept by | Lasts | Good for |
|---|---|---|---|
| Local token | The host's computer: the file `token` in the host's state folder, readable by the user only | Always | Everything, from loopback only |
| Pairing code | Nobody | One use, 5 minutes | A device token |
| Device token | The device; the host keeps its SHA-256 | Until the device is removed | All but the messages marked *app* below |

A code and a token are 32 random bytes in base64url without padding. A host compares them in constant time.

## A connection, from its start

1. The device makes the channel (not on loopback).
2. The client's first message is `hello` or `pair`. Anything else closes the connection, and so do 10 seconds without
   one. A wrong token or code is answered with `error` (`invalid token`, `invalid pairing code`), then closed.
3. The host answers `welcome` (after `paired`, when pairing), then all it keeps: `sessions`, `failures`, `folders`,
   `tabLayout`, `keepAwake`, `keepAwakeOptions`, `macInUse`, `shellSettings`, and what applies of `pushState`,
   `notice`, `noticeAlert`, `accountUsage`, `noticeSeen`, `startAtLogin`, `devices`. A client takes them in any order.
4. From then on the host says what changed, by the same messages. A list always replaces the one before.
5. A device asks `routes`, and keeps the answer: next time it tries each, a second apart, and uses the first whose
   host answers with the right key. It says `hello` or `pair` on that one alone.

A client that lost its connection makes a new one and starts over. Nothing is resumed but terminal output
([below](#watching-a-session)).

## Watching a session

`attach` is answered with, in this order:

1. `attached`: the session as it is.
2. `replaying`: `from` is the place in the session's output of the first byte that follows.
3. Output frames: the screen written out as terminal output, or only what the client missed.
4. `replayed`: what follows is live. Then `resized`.

**Places.** The client counts: `from`, plus every byte of output since. After a lost connection it attaches with that
number as `have`. When the answer's `from` is the same number, the host goes on from there and the terminal is kept.
With any other, the client starts a new, empty terminal for what comes.

**History.** `history` asks for that many lines above the screen, the nearest ones; left out, for all. `above` says
how many there are. To show more, attach again with a larger `history`.

**During a replay** a client sends the host none of its emulator's own answers (cursor position, device attributes,
colors, focus): the program asked long ago. What the user types is sent.

**Size.** A terminal has one size and the client in use decides it:

- `attach` and `resize` say what would fit here. They change the session only when this client drives it or is alone.
- `takeControl`, or typing, makes this client the driver.
- `resized` tells every attached client the size, and whether it is the driver. One that is not draws the grid it was
  told, not the one that would fit, so that lines fall in the same places.
- A size is kept between 2 and 1,000 each way.
- Wait a moment (the apps: 120 ms) before a `resize`: layouts change in bursts, and each makes the program draw again.

**Input** is what a terminal sends: UTF-8 and the usual key sequences, as the modes of the program ask. Text sent as a
whole, longer than 64 characters or of several lines, goes as a bracketed paste when the program asked for mode 2004,
its lines ended with Return (`\r`) and every other control character but tab taken out; the Return that submits it is
sent on its own about 80 ms later.

`exited` ends it; the session is then gone from `sessions` too.

## Messages from a client

*App*: only from the host's own app (the local token); others get `error` `not allowed`. *Device*: only from a paired
device.

| Message | Fields | From | Means, and what answers it |
|---|---|---|---|
| `hello` | `token`, `client`, `kind?` | All | Signs in. `client` is the device's name, `kind` a `DeviceKind`. → `welcome` |
| `pair` | `code`, `device`, `kind?` | Device | Trades a pairing code for a token. → `paired`, `welcome` |
| `createPairingCode` | | App | A new code; the one before stops working. → `pairingCode` |
| `cancelPairingCode` | | App | The code stops working |
| `listDevices` | | App | → `devices` |
| `revokeDevice` | `id` | App | Takes a device's token away and closes its connections. → `devices` |
| `setRemoteWay` | `_0`: `RemoteWay`, `on` | App | Listen on a way, or stop. → `remoteWays` |
| `checkRemoteWays` | | App | Look at the ways now. → `remoteWays` |
| `routes` | | Device | Where else is this host? → `routes`, now and whenever it changes |
| `list` | | All | → `sessions` |
| `agents` | `refresh` | All | Which agents are installed; `refresh` looks again. → `agents` |
| `create` | `_0`: `CreateRequest` | All | Starts a session and attaches the sender. → `attached` with `request`, or `error` with it |
| `attach` | `session`, `size`, `have?`, `history?` | All | Watch a session, [above](#watching-a-session). → `attached`…, or `error` `no such session` |
| `detach` | `session` | All | Stop watching |
| `resize` | `session`, `size` | All | This client's room changed |
| `takeControl` | `session`, `size` | All | The user is using the session here. → `resized` |
| `kill` | `session` | All | Ends it: hang-up, then a forced end 3 seconds later. → `exited`, `sessions` |
| `addFolder` | `path` | All | → `folders`, or `error` |
| `removeFolder` | `path` | All | Takes it off the list; nothing on the disk changes. → `folders` |
| `moveFolder` | `path`, `before?` | All | Puts it before another, or last. → `folders` |
| `accountUsage` | `refresh` | All | What the agents' accounts have left. → `accountUsage` |
| `setTabLayout` | `_0`: `TabLayout` | All | → `tabLayout`, to the *other* clients |
| `setStartAtLogin` | `_0`: Bool | All | Start the host with the user's login. → `startAtLogin` |
| `setKeepAwake` | `_0`: Bool | All | Keep the computer awake while sessions run. → `keepAwake` |
| `setKeepAwakeOptions` | `_0`: `KeepAwakeOptions` | All | → `keepAwakeOptions` |
| `agentSetupStatus` | | All | What each agent has of AgentTerm's hooks. → `agentSetup` |
| `runAgentSetup` | `agent?`, `remove` | All | Adds the hooks, or takes them out; all installed agents without `agent`. → `agentSetup`, twice |
| `listDirectory` | `path?` | All | The folders inside one, or inside home. → `directory`, or `error` |
| `dismissFailure` | `id` | All | Seen. → `failures`, to all |
| `setShellSettings` | `_0`: `ShellSettings` | All | How shells start. → `shellSettings`, or `error` |
| `answer` | `session`, `to`: `AgentState`, `text`, `picked?`: [text] | All | Replies to an agent. Dropped with an `error` unless the agent is still exactly in the state `to`. `picked` are the choices of a question that takes several, `text` then what the user adds, or empty |
| `appInFront` | `_0`: Bool | All | The app on the host's computer is in front, or no longer. → `macInUse` |
| `deviceInBackground` | `_0`: Bool | Device | The app is away: tell it through Apple. Sent at each change and after connecting |
| `noticeSeen` | `session`, `state` | All | The user saw what the agent said. → `noticeSeen`, to the *others* |
| `used` | | All | A key or a click in the app on the host's computer |
| `pushRegister` | `_0`: `PushRegistration` | Device | → `pushState` |
| `pushUnregister` | | Device | → `pushState` |
| `handleNotice` | `id`, `how` | All | Opened, answered or dismissed here. → `noticeHandled`, to all |
| `liveActivity` | `token?`, `startToken?` | Device | The tokens of the iPhone's Live Activity |
| `savePicture` | `id`, `session`, `data` | All | A JPEG or PNG of at most 10 MB for the session's agent. → `pictureSaved` |
| `readFile` | `id`, `session`, `path` | All | A few at a time: more are refused. A Markdown file (at most 2 MB) or a picture (20 MB), the path as the terminal shows it: whole, from `~`, or relative to the folder of the program in front, then of the session. → `fileRead` |
| `openWeb` | `id`, `port` | All | The user opens a web server of the computer's. → `web` |
| `tunnelOpen` | `id`, `port` | All | A connection to that port of the computer, by a number the client picks; its bytes may follow at once. At most 64 are open |
| `tunnelTook` | `id`, `bytes` | All | The client took so many more bytes of it. See [below](#web-servers-of-the-computer) |
| `tunnelClose` | `id` | All | |

## Messages from a host

| Message | Fields | Means |
|---|---|---|
| `welcome` | `version`, `host`, `release?`, `revision?` | Signed in. `version` is the protocol, `host` the computer's name, `release` "0.16.0" |
| `sessions` | `_0`: [`SessionInfo`] | All of them, whenever one changes |
| `agents` | `_0`: [`AgentInfo`] | |
| `folders` | `_0`: [text] | The project folders, in order |
| `attached` | `_0`: `SessionInfo`, `request?` | You watch this session. `request` is the `create`'s `requestID` |
| `replaying` | `session`, `from`, `above?` | Earlier output follows |
| `replayed` | `session` | Live from here |
| `resized` | `session`, `size`, `driver`, `by?`: `SizeDriver` | `driver`: it is your size. Otherwise `by` says whose |
| `exited` | `session`, `status` | The program ended |
| `error` | `_0`: text, `request?` | A sentence to show, or one of [these](#errors) |
| `paired` | `device`, `token` | Said once: keep the token |
| `pairingCode` | `code`, `expiresAt` | |
| `remoteWays` | `_0`: [`RemoteWayState`] | To the app |
| `routes` | `_0`: [`MacRoute`] | To a device: every way to this host now |
| `devices` | `_0`: [`DeviceInfo`] | To the app |
| `directory` | `_0`: `DirectoryListing` | |
| `accountUsage` | `_0`: [`AccountUsage`] | |
| `tabLayout` | `_0`: `TabLayout` | |
| `keepAwake` | `_0`: Bool | |
| `keepAwakeOptions` | `_0`: `KeepAwakeOptions` | |
| `agentSetup` | `_0`: `AgentSetupReport` | |
| `startAtLogin` | `_0`: Bool | Never sent by a host that cannot: show no switch then |
| `failures` | `_0`: [`PartFailure`] | What stopped by itself and nobody has seen |
| `shellSettings` | `_0`: `ShellSettings`, `loginShell`, `shells` | |
| `macInUse` | `_0`: Bool | Someone is at the host's computer |
| `noticeSeen` | `session`, `state` | Seen on another device: hide it here |
| `pushState` | `_0`: `PushState` | To a device |
| `notice` | `_0`: `Notice` | New: for the app's own banner. Not a notification yet |
| `noticeAlert` | `id`, `notice?` | Now show it as a system notification |
| `noticeHandled` | `id`, `handled` | Take it away wherever it is shown |
| `pictureSaved` | `id`, `path?`, `problem?` | The picture is in this file until the session ends; or why it is not. The path has no space: paste it, then a space, then the words |
| `fileRead` | `id`, `file`: {`path`, `data?`, `modifiedAt?`, `problem?`} | What is in the file, or why it is not shown, a sentence |
| `web` | `id`, `ports`, `problem?` | Something answers there, or why not, a sentence. `ports` are others that programs of this host's sessions listen on |
| `tunnelTook` | `id`, `bytes` | The host's side took so many more bytes |
| `tunnelClosed` | `id` | The server closed it, or nothing is there. Every byte came before |

The `id` of the first three is the client's own number for what it asked, given back to it.

### Web servers of the computer

A client shows a page of a server that only the computer itself can reach by carrying its connections (since 48). For
each, it sends `tunnelOpen`, then bytes in frames of kind 4 both ways. Each side counts what it sent of a connection and
was not yet told is taken: never more than 256 KB, or it waits. Each says `tunnelTook` once it passed on 64 KB more.
The host connects to `127.0.0.1`, then `::1`, never to another machine and never to its own port.

## Errors

Most are sentences for the user. These are codes, which a client puts into words:

| Text | When |
|---|---|
| `invalid token`, `invalid pairing code` | The connection is closed after it |
| `malformed message` | A message the host does not have or cannot read. Before signing in, it is closed after it |
| `message too large` | Over 64 MB. The connection goes on |
| `not allowed` | A message for the app or a device only |
| `no such session` | |

## Types

`?` may be missing. Numbers are whole unless said.

| Type | Fields |
|---|---|
| `TermSize` | `cols`, `rows` |
| `SessionInfo` | `id`, `title`, `cwd`, `size`, `createdAt`, `agent?`, `summary?`, `conversationID?`, `usage?`: `SessionUsage`, `state?`: `AgentState`, `activity?`: `AgentActivity`, `stateNote?`, `unseen?`, `typedAgent?`, `link?`: {`hooks?`}, `running?` |
| `CreateRequest` | `command?` (left out: a shell), `cwd?` (left out: home), `title?`, `size`, `typed?` (typed for the user, without Return), `requestID?` |
| `AgentInfo` | `id`, `name`, `path?` (left out: not installed) |
| `AgentState` | `working` {`since`} · `waitingForPermission` {`_0`: `AgentQuestion`} · `waitingForAnswer` {`_0`: `AgentQuestion`} · `done` {`said?`, `stopped?`}. `stopped`, why the turn ended early: `limit` · `signIn` · `error` · `interrupted`, or one to come, to be shown as `error` |
| `AgentActivity` | `kind?`: `command` · `editing` · `reading` · `searching` · `web` · `compacting`, or one to come, to be left out; `subagents?`, how many. Shown while the state is `working`; `compacting` in any state but the two that wait |
| `AgentQuestion` | `text`, `choices`: [text], `number?`, `of?`, `several?`, `details?`: [text], what the agent says of each choice |
| `SessionUsage` | `model?`, `contextTokens?`, `contextWindow?`, `limits`: [{`windowMinutes`, `usedPercent`, `resetsAt?`}], `premiumRequests?`, `effort?`. Percentages and requests may have a fraction |
| `AccountUsage` | `agent`, `plan?`, `showsRemaining`, `groups`: [{`title?`, `note?`, `limits`: [{`id`, `title`, `shortTitle`, `usedPercent`, `resetsAt?`, `detail?`}]}], `notes`: [{`label`, `value`}], `fetchedAt`, `problem?` |
| `DeviceKind` | Text: `mac` · `iphone` · `ipad`, or what a new client calls itself, such as `android`, in lower case |
| `DeviceInfo` | `id`, `name`, `pairedAt`, `lastSeenAt?`, `isConnected`, `kind?` |
| `SizeDriver` | `name`, `kind?` |
| `RemoteWay` | `local` · `tailscale`. **Closed** |
| `MacRoute` | `way`, `host` |
| `RemoteWayState` | `way`, `on`, `readiness`: `ready` · `notInstalled` · `needsLogin` · `notConnected`, `host?` |
| `TabLayout` | `order`: [text], `pinned`: [text], in no order. A session's tab is `s:<id>:<createdAt, whole seconds>`. Names that are not known are kept as they are |
| `KeepAwakeOptions` | `display`, `onlyOnPower`, `minutes?`, `until?` (the host's to set), `onlyWhileWorking` |
| `ShellSettings` | `program?` (left out: the login shell), `startup` |
| `DirectoryListing` | `path`, `parent?`, `folders`: [text], `isHome` |
| `AgentSetupReport` | `agents`: [{`agent`, `name`, `installed`, `hooks?`, `oldServer?`, `statusLine?`, `sharedServerOff?`, `steps`, `removeSteps`, `note?`, `problem?`}], `busy`: [text]. A step is {`title`, `command`} |
| `PartFailure` | `id`, `part` (text, open: `host`, `session`, `keepAwake`, `statusLine`, `push`, `savedState`, `listener`…), `name?`, `at`, `ended`: [{`name`, `cwd`, `agent?`}], `restarted`, `broken`, `reason?` |
| `Notice` | `id`, `at`, `session?`, `name`, `folder`, `kind`: `agent` {`_0`: `AgentState`} · `failure` {`_0`: `PartFailure`}, `handled?` |
| `handled` | `at`, `how`: `answered` · `opened` · `dismissed` · `movedOn` |
| `PushRegistration` | `token` (Apple's, in hex), `key` (32 bytes), `mac` (the device's own name for this host) |
| `PushState` | `off` · `on` · `unavailable` {`reason`} |

Agents are named `claude`, `codex`, `agy` and `copilot`. The list is open: one that is not known is shown by its name.

## Notices

The host decides what the user is told, once, for every device:

1. `notice`, at once: a banner inside the app.
2. `noticeAlert`, about 10 seconds later when nobody has handled it, at once for a failure that stopped work: a system
   notification.
3. `noticeHandled`: take both away.

A client says `handleNotice` when the user opens or dismisses one, and `answer` when they reply. A permission is
answered with `Allow` or `Deny`, and only when the question's `choices` are those two: otherwise the user is sent to
the session.

Questions an agent asks together come one after another, each a state of its own with its `number` and how many they
are (`of`): the host types the answer to one, tells the next as the agent's terminal shows it, and submits them once the
last is answered. A question that takes `several` choices is answered with `picked`; where it is told, its choices are
no buttons, since one press would answer it with one of them. The fields are left out where there is nothing to
say, and a host takes an answer whose `to` lacks all four from a client that does not know them.

A client that keeps running in the background needs nothing more. One the system stops needs push.

## Push

Only Apple's is there today. The device makes a 32-byte key for each host and hands it over with its push token
(`pushRegister`). The host seals each notice with it and gives it to the relay, which cannot read it
([relay/README.md](../relay/README.md) has its requests).

- Sealed: AES-256-GCM, nonce + ciphertext + tag, in base64, at most 3,000 characters. The authenticated data is the
  notification's identifier, `<mac>-<notice id>`, which is also its collapse id.
- Inside: JSON with `id`, `session?`, `name`, `folder`, `state?` (shortened), `stateDigest?`, `title?`, `body?`.
- `stateDigest` is the first 16 bytes, in hex, of SHA-256 over the *whole* state as compact JSON with its keys sorted,
  `/` written as `\/`, and other characters as UTF-8. Of a question only `text` and `choices` are in it, so that
  releases before 2.0 make the same. The device compares it with the digest of the state it is
  told, so both must make the very same bytes: `bytes.json` has samples.

**Another push service** (Google's, a browser's) needs a new kind of registration in the protocol and a new request
of the relay. The seal and what is inside can stay as they are.

## What a client must do

- [ ] Make the channel on every way but loopback, and refuse `local` without it.
- [ ] Keep the token in the system's safe store; never write it, or a code, in a log.
- [ ] Ask before pairing from a link opened from outside the app.
- [ ] Send nothing before `hello` or `pair`; keep what is asked meanwhile and send it after.
- [ ] Say its `kind`: without one it is told no notices.
- [ ] Replace what it shows with what the host says; never guess a state that was not told.
- [ ] Say so when the connection is lost, and why, and try again. A host that is quiet for a few seconds is pinged.
- [ ] Draw the size it is told when it does not drive the session.
- [ ] Hold back the emulator's answers during a replay.
- [ ] Leave out messages the host does not have, by the `version` of its `welcome`.
- [ ] Show `error`, `failures` and a host of another release to the user, never only in a log.

It may leave out what its system cannot do or its users do not need: a client that only lists sessions and opens one
needs `hello`, `pair`, `attach`, `detach`, `resize`, `takeControl` and input.

## What a host must do

- [ ] Listen on loopback and the ways that are on, never on a public address.
- [ ] Check the token of every connection, and take the local one from loopback only.
- [ ] Close who has not signed in after 10 seconds.
- [ ] Keep device tokens as SHA-256 only, and close a device's connections when it is removed.
- [ ] Keep running when the app closes: sessions outlive every client.
- [ ] Keep each session's screen in an emulator of its own, to write out on `attach`.
- [ ] Pass on the emulator answers of the driver only, and not take them for typing.
- [ ] Hold output back from a client that does not read (the hosts: past 8 MB), and catch it up later without a gap.
- [ ] Say everything it keeps to a client that connects, and every change to all.
- [ ] Take an agent's state from the agent's own hooks, and say none when it is not known
      ([AGENT-CLIS.md](AGENT-CLIS.md)).
- [ ] Answer a message it cannot read with `error` `malformed message`, and go on.

It may leave out `startAtLogin`, `accountUsage`, `agentSetup`, `keepAwake` or push by never sending them, or with
`pushState` `unavailable` and a reason. What it is asked and cannot do it answers with an `error` in words.

## What may differ

**Releases.** The version goes up whenever a message changes, and nothing older is owed anything until the official
release ([principle 6](rules/principles.md)). A client compares `welcome`'s `version` with its own, says so when they
are not the same, and goes on with what works. Not every change shows in the version, so both sides also hold to this:

| Met | Then |
|---|---|
| A field that is not known | Left alone |
| A field marked `?` that is missing | As not known, never as an error |
| A message that is not known | Not read: a host answers `malformed message`, a client says so once and goes on |
| A value of a **closed** choice that is not known | The *whole message* is not read |
| An agent, a `kind` of device, a `part`, a tab name that is not known | Shown or kept as it is |

**A client's `kind`** is always said: a host sends its notices (`notice`, `noticeAlert`, `noticeHandled`) only to a
client that says what it is. Releases up to 0.16 read only the three kinds of the Mac and iPhone apps, and close a connection
that says another with `malformed message`; apps of those releases cannot read a `resized` or `devices` that names
another. A new client that has to work with them says `mac`, as the Windows app does.

**Systems.** Nothing here is about macOS but names (`macInUse`, `MacRoute`, `mac` in a registration), which mean the
host's computer whatever it runs. Paths are the host's own: a client shows them, and never takes them apart by `/`
alone, since a host on Windows has `\`.

**Closed today, to be opened first.** A new client or way meets these:

- **`RemoteWay`.** A new way needs a new protocol version on both sides.
- **Push** is Apple's only.

## Making a new one

A client goes in `clients/<system>/`, with its own code, tests and build scripts, as `clients/windows/` has. What the
Mac and iPhone apps share in Swift is in `clients/Sources/`; one in another language takes nothing from there but this
contract.

In the order that shows something soonest, each step checked before the next:

1. Read and write `messages.json` and the frames of `bytes.json` without losing anything.
2. Make the bytes of `channel.json` from its keys.
3. Pair with a host of the development build on the same computer: `make run`, then the link of
   `agenttermd pairing-link`.
4. List sessions, open one, type. Then size, and coming back after a lost connection.
5. Agents: their states, `notice`, `answer`.
6. Everything else the system can do.

A host is made in the same order from the other side, and tried with the iPhone app or the Mac app as its client.
`clients/windows/` is both, in C++, made from the outside: the best example to read next to this.

**When the protocol changes**, in one commit: the Swift and the C++ sides, the version in both, the number of a new
message in `ClientMessage.since`, the tables here, and the samples
(`AGENTTERM_WRITE_CONTRACT=1 swift test --filter ContractTests`). Every other client is then changed from the
difference of this file.
