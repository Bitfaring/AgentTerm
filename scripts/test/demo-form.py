#!/usr/bin/python3
"""A stand-in for Claude Code asking several questions in one call, for the
tests (#382). It draws the form Claude Code 2.1.358 was seen to draw on
2027-01-02 and takes the keys it was seen to take: Return picks the marked
choice and goes on, or ticks it where several are taken; Tab and the arrows to
the sides go between the questions; the last is followed by "Submit answers".

  demo-form.py [questions.json]

It tells its hooks of the call, as `claude`, with AGENTTERM_DEMO_TOOL,
AgentTerm's program, AGENTTERM_DEMO_FORM_AFTER seconds after it starts (at once
without it), and writes what it was answered, a list with a list for each
question, in AGENTTERM_DEMO_FORM_ANSWERS. Then it is done, and stays.
"""
import json
import os
import re
import signal
import subprocess
import sys
import textwrap
import time
import tty

QUESTIONS = [
    {"question": "Which color?", "header": "Color", "multiSelect": False, "options": ["Red", "Green", "Blue"]},
    {"question": "Which toppings do you want on the pizza that is ordered for the whole team?", "header": "Toppings", "multiSelect": True,
     "options": ["Ham", "Corn", "Olive"]},
    {"question": "Which size?", "header": "Size", "multiSelect": False, "options": ["Small", "Large"]},
]
TOOL = os.environ.get("AGENTTERM_DEMO_TOOL")
OWN = "Type something else"


def tell(event, told):
    if TOOL:
        subprocess.run([TOOL, "hook", "claude", event], input=json.dumps(dict(told, hook_event_name=event)).encode(), check=False)


class Form:
    def __init__(self, questions):
        self.questions = questions
        self.at = 0
        self.mark = 0
        self.ticked = [set() for _ in questions]
        self.own = ["" for _ in questions]

    @property
    def several(self):
        return self.at < len(self.questions) and self.questions[self.at]["multiSelect"]

    def rows(self):
        """How many rows can be marked."""
        if self.at == len(self.questions):
            return 2
        return len(self.questions[self.at]["options"]) + (2 if self.several else 1)

    def go(self, to):
        if 0 <= to <= len(self.questions) and len(self.questions) > 1:
            self.at, self.mark = to, 0

    def press(self, key):
        """One key; returns True once the form is submitted, False when it is left."""
        if key == "\x1b":
            return False
        if key in ("\x1b[A", "\x1b[B"):
            self.mark = min(max(0, self.mark + (1 if key == "\x1b[B" else -1)), self.rows() - 1)
        elif key in ("\x1b[C", "\t"):
            self.go(self.at + 1)
        elif key == "\x1b[D":
            self.go(self.at - 1)
        elif self.at == len(self.questions):
            if key == "\r":
                return self.mark == 0
        else:
            return self.answer(key)
        return None

    def answer(self, key):
        count = len(self.questions[self.at]["options"])
        if key == "\r":
            if self.several and self.mark <= count:
                self.ticked[self.at] ^= {self.mark}
                return None
            if not self.several:
                if self.mark == count and not self.own[self.at]:
                    return None
                self.ticked[self.at] = {self.mark}
            if len(self.questions) == 1:
                return True
            self.go(self.at + 1)
        elif self.mark == count:
            self.own[self.at] = self.own[self.at][:-1] if key == "\x7f" else self.own[self.at] + key
            if self.several:
                self.ticked[self.at].add(count)
        return None

    def answers(self):
        return [[(one["options"] + [self.own[index]])[row] for row in sorted(self.ticked[index])] for index, one in enumerate(self.questions)]

    def draw(self):
        width = max(20, os.get_terminal_size(sys.stdout.fileno()).columns)
        lines = ["❯ Ask me what you need to know", "─" * width]
        if len(self.questions) > 1:
            lines.append("  Ask  " + "   ".join(one["header"] + (" ✔" if self.ticked[index] else "") for index, one in enumerate(self.questions)) + "   Submit")
        sign = lambda row: "❯" if row == self.mark else " "
        if self.at == len(self.questions):
            lines += ["  %s: %s" % (one["header"], ", ".join(given)) for one, given in zip(self.questions, self.answers())]
            lines += ["", "  %s 1. Submit answers" % sign(0), "  %s 2. Cancel" % sign(1)]
        else:
            one = self.questions[self.at]
            asked = textwrap.wrap(one["question"], width - 6)
            lines += ["  " + ("│ " if len(asked) > 1 else "") + line for line in asked] + [""]
            for row, choice in enumerate(one["options"] + [self.own[self.at] or OWN]):
                tick = ("[✔] " if row in self.ticked[self.at] else "[ ] ") if self.several else ""
                lines.append("  %s %d. %s%s" % (sign(row), row + 1, tick, choice))
                if row < len(one["options"]):
                    lines.append("       Says more of it")
            if self.several:
                lines.append("  %s    %s" % (sign(len(one["options"]) + 1), "Next" if len(self.questions) > 1 else "Submit"))
            height = os.get_terminal_size(sys.stdout.fileno()).lines
            if len(lines) + 2 > height:
                # In a low terminal, the marked row alone, as it does.
                row = min(self.mark, len(one["options"]))
                first = next(index for index, line in enumerate(lines) if line[4:].startswith("%d. " % (row + 1)))
                lines = lines[1:2] + ["  " + one["question"], lines[first], "  +%d more options" % len(one["options"])]
        lines += ["", "  enter to select · esc to cancel"]
        sys.stdout.write("\x1b[2J\x1b[H" + "\r\n".join(lines))
        sys.stdout.flush()


def main():
    ended = None
    questions = QUESTIONS
    if len(sys.argv) > 1:
        with open(sys.argv[1]) as given:
            questions = json.load(given)
    tty.setraw(sys.stdin.fileno())
    tell("SessionStart", {})
    time.sleep(float(os.environ.get("AGENTTERM_DEMO_FORM_AFTER") or 0))
    form = Form(questions)
    signal.signal(signal.SIGWINCH, lambda *_: form.draw() if ended is None else None)
    form.draw()
    asked = [dict(one, options=[{"label": choice, "description": "Says more of it"} for choice in one["options"]]) for one in questions]
    for event in ("PreToolUse", "PermissionRequest"):
        tell(event, {"tool_name": "AskUserQuestion", "tool_input": {"questions": asked}})
    while ended is None:
        received = os.read(sys.stdin.fileno(), 4096).decode(errors="ignore")
        if not received:
            return
        for key in re.findall(r"\x1b\[[A-D]|\x1b|[\r\t\x7f]|[^\x00-\x1f\x7f]+", received):
            ended = form.press(key)
            if ended is not None:
                break
        form.draw()
    if ended and os.environ.get("AGENTTERM_DEMO_FORM_ANSWERS"):
        with open(os.environ["AGENTTERM_DEMO_FORM_ANSWERS"], "w") as written:
            json.dump(form.answers(), written)
    sys.stdout.write("\x1b[2J\x1b[H⏺ Answered Claude's questions\r\n\r\n❯ ")
    sys.stdout.flush()
    tell("PostToolUse", {"tool_name": "AskUserQuestion"})
    time.sleep(0.5)
    tell("Stop", {"last_assistant_message": "All answered." if ended else "Never mind."})
    while os.read(sys.stdin.fileno(), 4096):
        pass


main()
