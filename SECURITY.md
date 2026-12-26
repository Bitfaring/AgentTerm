# AgentTerm Security Policy

## Reporting a problem

Please do not open a public issue for a security problem. Report it privately
with **Report a vulnerability** on the repository's
[Security tab](https://github.com/Bitfaring/AgentTerm/security), or by
email to the address on the [support page](https://bitfaring.com/products/agentterm/support/). Say which version of
AgentTerm, on which macOS and iOS, and how to reproduce it.

Fixes go into the newest release. Older versions are not patched.

## Read this first

AgentTerm's host gives whoever connects a shell on your Mac, as you. Reach it
from the Mac itself or by one of the ways you turn on when you pair a device:
your local network, [Tailscale](https://tailscale.com) or Cloudflare Mesh.
**Do not forward its port to the internet.**

## What AgentTerm does to protect you

| | |
|---|---|
| Who can reach the host | It listens on `127.0.0.1` and on the addresses of the ways that are on. Tailscale is on from the start; the local network and Cloudflare Mesh are off until you turn them on, and turning a way off disconnects the devices that came by it. It never listens on a public address. |
| Who can connect | Every connection needs a token. Unauthenticated connections are closed after 10 seconds, and tokens and codes are compared in constant time. |
| What goes between a device and the Mac | It is encrypted from one to the other by AgentTerm itself (Noise, `NNpsk0_25519_ChaChaPoly_SHA256`), with a key both already have: the pairing code while pairing, then the device's token. On the local network and Cloudflare Mesh nothing is said without it. |
| Pairing an iPhone | The Mac shows a code that works once, for five minutes, and only while the pairing screen is open. The phone trades it for a token of its own. |
| Taking a device off | Each paired device has its own token, which the Mac can revoke under **Pair iPhone**. |
| The Mac's own token | It is kept in a file only you can read (mode 0600) and is accepted only on connections that arrive on the loopback interface, so it is no use from another machine. |
| Your data | What your terminals show, your prompts, files and folders never leave your devices. The released apps can send crash reports (if you agree) and counts of which features are used (can be switched off) through Firebase; a build from source sends nothing. AgentTerm has no account; its one server is the small relay the released apps send notifications through to Apple, which sees no content and keeps nothing. See [PRIVACY.md](https://bitfaring.com/products/agentterm/privacy/). |
| Files you preview | A Markdown preview runs nothing from the file: HTML in it is turned into Markdown, and scripts and styles are not interpreted. |

## What it does not protect against

- **Anyone with a valid token has your shell.** A paired phone that is lost
  or unlocked by someone else can run anything you can, until you revoke it
  on the Mac.
- **Over Tailscale, an earlier release on one side is still let in without
  AgentTerm's own encryption.** Tailscale (WireGuard) then encrypts what goes
  between them. Between the app and its host on the Mac nothing is encrypted:
  it stays on the loopback interface.
- **Other devices on the network of a way that is on can reach the port.**
  They still need a token, but the port is visible to them: those on your
  Wi-Fi, in your tailnet and the nodes shared into it, or in your Cloudflare
  organization.
- **Agents act with your permissions.** AgentTerm starts the agent CLIs you
  have installed; what they do in a session, and the macOS permissions you
  grant AgentTerm on their behalf, are theirs to use.
- **Account usage reads the agents' sign-ins.** To show what your account has
  left, AgentTerm reads each agent's sign-in on your Mac and sends it only to
  the service that issued it. `agenttermd --no-account-usage` turns this off.
- **No protection against flooding** of the port by something already on that
  network.

The design behind this is in [docs/DESIGN.md](docs/DESIGN.md).
