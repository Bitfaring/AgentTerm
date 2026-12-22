# Rule 5. How an issue is written, as the owner decided (2026-11-19; English only since 2026-12-14)

Part of the rules in [`CLAUDE.md`](../../CLAUDE.md), which says when this file is read.

Every issue, a bug or not, is written in English only:

1. **The body**: what was seen or is wanted, what was tried, what is not known yet, what was decided. Its boxes (`- [ ]`) are ticked as the work is done.
2. **`## Read`** before the definition of done: the sections of `docs/` and the source files a session must read to do this issue, each by its heading or path, and no more than it needs.
3. **`## Definition of done`** at the end: a numbered list of what must be true for that issue to be closed, written for it, not copied. It takes from rule 2 and the principles what applies:
   - what has to be decided or found out first, and by whom (the owner's choice, a real agent tried at its version);
   - for a bug, a test that fails because of it and is seen failing, then passes and stays; the root cause found and taken away; or principle 8's way, 5 tries not reproduced and said so;
   - what the change must do and must never do, both apps where principle 1 asks it, the words in `AgentTermProtocol` (principle 9), the protocol's number raised for a changed message (principle 6);
   - which docs say it (`client/apple/docs/SPEC.md`, `client/apple/docs/DESIGN.md`, `client/apple/docs/TESTING.md`, the privacy policy at https://bitfaring.com/products/agentterm/privacy/, `client/apple/docs/PERFORMANCE.md`), and the case a test names;
   - which layers of rule 2's table are run, and which pictures are looked at;
   - `make format` and `make lint`, committed on the milestone's branch and pushed, CI on the branch green.

When an issue changes (a decision, a finding, what is done), its body is changed to say so. Comments are in English.
