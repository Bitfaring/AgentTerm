# CLAUDE.md

Guidance for Claude Code, and any other coding agent, working in this repository.

## What this is

AgentTerm 2: a terminal with tabs, hosts on macOS, Windows and Linux, remote viewers on iPhone, Android and the
browser. Started from nothing on 2026-12-19; it shares no code with AgentTerm 1 (`../AgentTerm`), whose documents
are read for what was learned, never copied as they stand.

Read [`docs/DESIGN.md`](docs/DESIGN.md) before any work. Its section 2 says what the owner decided and what is
only proposed: a proposal is not built on until the owner says yes.

## What always holds

- **Scope is terminal, tabs, remote.** No agent features, Git, files, editor, browser, MCP or hooks, unless the
  owner asks.
- **Performance and memory come first.** A choice is made on measurements, not on expectations. Every figure in
  `perf/budgets.toml` (once it exists) is a hard limit: a change that goes over one is not done.
- **Native per platform.** No WebView, no cross-platform UI kit, no async runtime in the core.
- **Vietnamese typing works everywhere** (DESIGN section 11), tried by hand, not assumed.

## Always asked first

Creating the GitHub repository or changing its visibility, pushing, releasing, adding a dependency the design does
not name, upgrading a toolchain, and anything of the user's own (their installed apps, Tailscale, devices).

## Conventions

- Code, comments, commit messages and everything under `docs/` are in English. Conventional Commits.
- No force push, no rewriting of history, no deleting of branches. LF line endings.
- Formatters: `cargo fmt` and `cargo clippy -D warnings` (Rust), `swift format` (Swift), `clang-format` (C++),
  `ktlint` (Kotlin), once each part exists.
