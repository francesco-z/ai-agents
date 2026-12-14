#!/usr/bin/env python3
# PreToolUse + PermissionRequest hook for dcode. dcode has no allow/ask/deny rule
# files, so this evaluates the Claude-format rules that install.sh copies from
# .deepagents/guardrails.json (installed to $DEEPAGENTS_HOME/guardrails.json) against each call.
#   PreToolUse        deny rule matches            -> block the call
#   PermissionRequest deny matches -> block; ask matches or nothing matches -> leave it
#                     to the human prompt; allow matches (every segment of a shell
#                     command) -> approve without a prompt
import fnmatch
import json
import os
import re
import sys

HOME = os.path.expanduser("~")
RULES = os.path.join(os.environ.get("DEEPAGENTS_HOME") or os.path.join(HOME, ".deepagents"), "guardrails.json")

PATH_GROUPS = {
    "Edit": {"Edit", "Write", "NotebookEdit", "delete"},
    "Write": {"Edit", "Write", "NotebookEdit", "delete"},
    "Read": {"Read", "Glob", "Grep", "LS"},
}


def glob_re(spec):
    return "".join(".*" if c == "*" else re.escape(c) for c in spec)


def path_re(spec):
    if spec.startswith("//"):
        spec = spec[1:]
    elif spec.startswith("~/"):
        spec = HOME + spec[1:]
    out, i = "", 0
    while i < len(spec):
        if spec.startswith("**/", i):
            out += "(?:.*/)?"
            i += 3
        elif spec.startswith("**", i):
            out += ".*"
            i += 2
        elif spec[i] == "*":
            out += "[^/]*"
            i += 1
        else:
            out += re.escape(spec[i])
            i += 1
    return out


def parse(rule):
    m = re.fullmatch(r"([^()]+?)(?:\((.*)\))?", rule)
    return m.group(1), m.group(2)


def segments(cmd):
    return [s.strip() for s in re.split(r"&&|\|\||[;|\n]", cmd) if s.strip()]


def bash_match(spec, text):
    if spec is None:
        return True
    if spec.endswith(":*"):
        return re.fullmatch(glob_re(spec[:-2]) + r"(?:\s.*)?", text, re.S) is not None
    return re.fullmatch(glob_re(spec), text, re.S) is not None


def target_path(tool_input, cwd):
    p = tool_input.get("file_path") or tool_input.get("path") or "."
    p = os.path.expanduser(p)
    if not os.path.isabs(p):
        p = os.path.join(cwd, p)
    return {os.path.abspath(p), os.path.realpath(p)}


def rule_matches(rule, tool, tool_input, cwd):
    rtool, spec = parse(rule)
    if rtool.startswith("mcp__"):
        return fnmatch.fnmatchcase(tool, rtool) if spec is None else False
    if rtool == "Bash":
        if tool != "Bash":
            return False
        cmd = tool_input.get("command", "")
        return any(bash_match(spec, s) for s in segments(cmd) + [cmd.strip()])
    if rtool in PATH_GROUPS:
        if tool not in PATH_GROUPS[rtool]:
            return False
        if spec is None:
            return True
        rx = re.compile(path_re(spec), re.S)
        return any(rx.fullmatch(p) for p in target_path(tool_input, cwd))
    return fnmatch.fnmatchcase(tool, rtool) and spec is None


def main():
    ev = json.load(sys.stdin)
    try:
        rules = json.load(open(RULES))["permissions"]
    except OSError:
        return
    tool = ev.get("tool_name", "")
    ti = ev.get("tool_input") or {}
    cwd = ev.get("cwd") or os.getcwd()
    event = ev.get("hook_event_name")

    cmd = ti.get("command", "")
    can_allow = not (tool == "Bash" and re.search(r"\$\(|`|<\(|>\(", cmd))

    denied = next((r for r in rules.get("deny", []) if rule_matches(r, tool, ti, cwd)), None)
    if denied:
        reason = f"Blocked by guardrails rule {denied}"
        if event == "PermissionRequest":
            out = {"hookEventName": event, "decision": {"behavior": "deny", "message": reason}}
        else:
            out = {"hookEventName": event, "permissionDecision": "deny", "permissionDecisionReason": reason}
        print(json.dumps({"hookSpecificOutput": out}))
        return
    if event != "PermissionRequest" or not can_allow:
        return
    if any(rule_matches(r, tool, ti, cwd) for r in rules.get("ask", [])):
        return
    calls = [{"command": s} for s in segments(cmd)] if tool == "Bash" else [ti]
    allow = rules.get("allow", [])
    if calls and all(any(rule_matches(r, tool, c, cwd) for r in allow) for c in calls):
        print(json.dumps({"hookSpecificOutput": {"hookEventName": event, "decision": {"behavior": "allow"}}}))


main()
