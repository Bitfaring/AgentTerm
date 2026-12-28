#!/usr/bin/env python3
"""Compares what an app held before and after rounds of opening and closing.

compare-heaps.py <heap before> <heap after> <leaks after> <rounds>

The first two are what `heap -s <pid>` said, the third what `leaks <pid>`
said. Fails when a kind of object the app itself makes grew by one or more
with each round, or when one of them is leaked.
"""

import re
import sys

# iOS frees no UIInputView, not even an empty one no one ever showed (seen on
# 27.3): it and its content hold each other. SwiftTerm makes one for each
# terminal, which the app takes away at once (#376).
HELD_BY_IOS = {"TerminalAccessory"}
# SwiftTerm keeps how the last paragraphs it drew are laid out, for all
# terminals together, and their lines' identities with them. It empties this
# once there are 256 (TerminalBidi.swift, `cacheState`): how many there are at a
# look says how full it is, not what a closed terminal left (#376). A paragraph is
# a line, or the several a long one wrapped to, so twice as many are let pass.
KEPT_UP_TO = {"BufferLine.RenderIdentity": 512}


def own_objects(path):
    """How many there are of each kind of the app's own."""
    counts = {}
    with open(path, errors="replace") as listing:
        for line in listing:
            words = line.split()
            # Count, bytes, average, name, language, program.
            if len(words) < 6 or not words[0].isdigit() or words[-2] != "Swift" or not words[-1].startswith("AgentTerm"):
                continue
            name = " ".join(words[3:-2])
            counts[name] = counts.get(name, 0) + int(words[0])
    return counts


def said(path, what):
    with open(path, errors="replace") as text:
        found = re.search(what, text.read())
    return found.group(1).strip() if found else "?"


def main():
    before_path, after_path, leaks_path, rounds = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
    before, after = own_objects(before_path), own_objects(after_path)
    if len(after) < 5:
        sys.exit(f"compare-heaps.py: heap named {len(after)} of the app's kinds: it did not look at the app")
    for name, path in (("before", before_path), ("after", after_path)):
        print(f"{name}: {said(path, r'Physical footprint: +(\S+)')} held, {said(path, r'All zones: [0-9]+ nodes [(]([0-9]+) bytes')} bytes allocated")
    print("leaks:", said(leaks_path, r"(\d+ leaks for [^\n]*)"))
    for name in sorted(HELD_BY_IOS & after.keys()):
        print(f"held by iOS itself: {name}, {before.get(name, 0)} to {after[name]}")
    for name in sorted(KEPT_UP_TO.keys() & after.keys()):
        print(f"kept up to {KEPT_UP_TO[name]}: {name}, {before.get(name, 0)} to {after[name]}")
    wrong = [
        f"{name}: {before.get(name, 0)} to {count} in {rounds} rounds"
        for name, count in sorted(after.items())
        if name not in HELD_BY_IOS and count > KEPT_UP_TO.get(name, 0) and count - before.get(name, 0) >= rounds
    ]
    with open(leaks_path, errors="replace") as text:
        report = text.read()
    if "leaks for" not in report:
        sys.exit("compare-heaps.py: leaks did not look at the app")
    wrong += [line.strip() for line in report.splitlines() if "ROOT" in line and any(f"<{name} " in line for name in after)]
    if wrong:
        sys.exit("compare-heaps.py: held after it was closed:\n  " + "\n  ".join(wrong))


main()
