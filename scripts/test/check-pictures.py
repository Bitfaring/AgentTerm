#!/usr/bin/env python3
"""Checks what an agent was sent with a picture from the iPhone (IOS-39).

    check-pictures.py <what it received, a JSON string a line> <the message>

Two pictures, each a path pasted by itself and a space; then the message;
then Return, apart. Each path is a JPEG no larger than is sent, and says
nothing of where it was taken."""
import json
import re
import subprocess
import sys

LONGEST = 2048

with open(sys.argv[1]) as kept:
    received = "".join(json.loads(line) for line in kept)
found = re.fullmatch(r"\x1b\[200~(/[^\x1b]+)\x1b\[201~ \x1b\[200~(/[^\x1b]+)\x1b\[201~ (.*)[\r\n]", received, re.DOTALL)
if not found or found[3] != sys.argv[2]:
    sys.exit(f"check-pictures.py: the agent did not get two pictures and the message; it received {received!r}")
for path in found.groups()[:2]:
    with open(path, "rb") as picture:
        data = picture.read()
    if not data.startswith(b"\xff\xd8\xff"):
        sys.exit(f"check-pictures.py: {path} is no JPEG")
    if b"GPS" in data or b"Apple" in data:
        sys.exit(f"check-pictures.py: {path} has what the camera wrote")
    said = subprocess.run(["sips", "-g", "pixelWidth", "-g", "pixelHeight", path], capture_output=True, text=True, check=True).stdout
    sides = [int(side) for side in re.findall(r"pixel\w+: (\d+)", said)]
    if not sides or max(sides) > LONGEST:
        sys.exit(f"check-pictures.py: {path} is {sides}, larger than {LONGEST}")
    print(f"{len(data)} bytes, {sides[0]}x{sides[1]}")
