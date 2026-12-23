#!/usr/bin/env python3
# In the place of Claude Code in a trial: asks as it does, through the hook it was given, and says the
# answer.
import json, subprocess, sys

settings = json.load(open(sys.argv[sys.argv.index("--settings") + 1]))


def tell(event, **what):
    hook = settings["hooks"][event][0]["hooks"][0]
    told = json.dumps({"hook_event_name": event, "session_id": "trial", **what})
    return subprocess.run([hook["command"], *hook["args"]], input=told, capture_output=True, text=True).stdout


answer = tell("PermissionRequest", tool_name="Bash", tool_input={"command": "rm -r build"})
print("heard:", json.loads(answer)["hookSpecificOutput"]["decision"]["behavior"], flush=True)
tell("Stop", last_assistant_message="It is built.")
input()
