# AgentTerm Security Policy

## Reporting a problem

Please do not open a public issue for a security problem. Report it privately
with **Report a vulnerability** on the repository's
[Security tab](https://github.com/Bitfaring/AgentTerm/security), or by
email to the address on the [support page](https://bitfaring.com/products/agentterm/support/). Say which version of
AgentTerm, on which macOS, Windows or iOS, and how to reproduce it.

Fixes go into the newest release. Older versions are not patched.

## Read this first

AgentTerm's host gives whoever connects a shell on your computer, as you. It is
reached from the computer itself, on your local network and over
[Tailscale](https://tailscale.com). Both ways are on from the start, and each
has a switch under **Pair Device**.
**Do not forward its port to the internet.**

## What AgentTerm does to protect you

| | |
|---|---|
| Who can reach the host | It listens on `127.0.0.1` and on the addresses of the ways that are on. The local network and Tailscale are both on from the start; turning one off disconnects the devices that came by it. It never listens on a public address. |
| Who can connect | Every connection needs a token. Unauthenticated connections are closed after 10 seconds, and tokens and codes are compared in constant time. |
| What goes between a device and the computer | It is encrypted from one to the other by AgentTerm itself (Noise, `NNpsk0_25519_ChaChaPoly_SHA256`), with a key both already have: the pairing code while pairing, then the device's token. On the local network nothing is said without it. |
| Pairing an iPhone | The computer shows a code that works once, for five minutes, and only while the pairing screen is open. The phone trades it for a token of its own. |
| Taking a device off | Each paired device has its own token, which the computer can revoke under **Pair Device**. |
| The Mac's own token | It is kept in a file only you can read (mode 0600) and is accepted only on connections that arrive on the loopback interface, so it is no use from another machine. |
| Your data | What your terminals show, your prompts and folders never leave your devices. The released apps can send crash reports (if you agree) and counts of which features are used (can be switched off) through Firebase, or on Windows through AgentTerm's relay to Google Analytics; a build from source sends nothing. AgentTerm has no account; its one server is a small relay, which the released apps send notifications through to Apple. It sees no content and keeps nothing. See [PRIVACY.md](https://bitfaring.com/products/agentterm/privacy/). |

## What it does not protect against

- **Anyone with a valid token has your shell.** A paired phone that is lost
  or unlocked by someone else can run anything you can, until you revoke it
  on the computer.
- **Over Tailscale, an earlier release on one side is still let in without
  AgentTerm's own encryption.** Tailscale (WireGuard) then encrypts what goes
  between them. Between the app and its host on the Mac nothing is encrypted:
  it stays on the loopback interface.
- **Other devices on the network of a way that is on can reach the port.**
  They still need a token, but the port is visible to them: those on your
  Wi-Fi, and in your tailnet and the nodes shared into it.
- **Agents act with your permissions.** AgentTerm starts the agent CLIs you
  have installed; what they do in a session, and the macOS permissions you
  grant AgentTerm on their behalf, are theirs to use.
- **Account usage reads the agents' sign-ins.** To show what your account has
  left, AgentTerm reads each agent's sign-in on your Mac and sends it only to
  the service that issued it. `agenttermd --no-account-usage` turns this off.
- **No protection against flooding** of the port by something already on that
  network.

The design behind this is in [docs/DESIGN.md](docs/DESIGN.md).
