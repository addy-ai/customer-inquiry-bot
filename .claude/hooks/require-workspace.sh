#!/usr/bin/env bash
# Claude Code hook (SessionStart + PreToolUse): blocks edits, commits and pushes when this repo
# is open outside addy-workspace, where the team rules in .claude/rules don't load.
# Source of truth: addy-workspace/scripts/workspace-guard. Change it there and re-run
# scripts/install-workspace-guard.sh; don't edit the copy inside a repo.
set -u

PROJECT_PATH="javascript/customer-inquiry-bot"

# Cloud sessions and CI check out the repo alone, by design.
if [ -n "${CLAUDE_CODE_REMOTE:-}" ] || [ -n "${CI:-}" ] || [ -n "${GITHUB_ACTIONS:-}" ]; then
  exit 0
fi

is_workspace() {
  [ -f "$1/.claude/rules/quality-security.md" ] &&
    [ -f "$1/scripts/setup.sh" ] &&
    head -n 1 "$1/CLAUDE.md" 2>/dev/null | grep -qx '# Addy AI workspace'
}

inside_workspace() {
  local dir
  dir="$(cd "$1" 2>/dev/null && pwd -P)" || return 1
  while [ -n "$dir" ] && [ "$dir" != "/" ]; do
    is_workspace "$dir" && return 0
    dir="$(dirname "$dir")"
  done

  return 1
}

# A worktree kept outside the workspace still counts when its main checkout is inside it.
main_checkout="$(git -C "${CLAUDE_PROJECT_DIR:-$PWD}" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)"
for start in "$PWD" "${CLAUDE_PROJECT_DIR:-}" "${main_checkout:+$(dirname "$main_checkout")}"; do
  [ -n "$start" ] && inside_workspace "$start" && exit 0
done

input="$(cat)"
read -r event action < <(printf '%s' "$input" | python3 -I -c '
import json, re, sys
d = json.load(sys.stdin)
event = d.get("hook_event_name", "")
tool = d.get("tool_name", "")
command = (d.get("tool_input") or {}).get("command", "") if tool == "Bash" else ""
ships = re.search(r"\bgit\b[^;&|]*\b(commit|push)\b|\bgh\s+pr\s+(create|merge)\b", command)
if tool and tool != "Bash":
    action = "block"
elif ships:
    action = "block"
else:
    action = "allow"
print(event, action)
' 2>/dev/null || echo "unknown allow")

why="This repo is open outside addy-workspace, so Addy's team rules (testing, security, worktrees, Jira) are not loaded."
fix="Clone the workspace and run its setup: git clone git@github.com:addy-ai/addy-workspace.git && addy-workspace/scripts/setup.sh, then start Claude in addy-workspace/$PROJECT_PATH."

if [ "$event" = "SessionStart" ]; then
  python3 -I -c '
import json, sys
why, fix = sys.argv[1], sys.argv[2]
print(json.dumps({
    "systemMessage": f"⛔ {why} Claude will not edit files, commit or push here. {fix}",
    "hookSpecificOutput": {
        "hookEventName": "SessionStart",
        "additionalContext": f"WORKSPACE GUARD: {why} Do not edit, create or delete files in this repo, by any tool or shell command, and do not commit, push or open PRs. You may read code and answer questions. Before anything else, tell the dev: {fix}",
    },
}))
' "$why" "$fix"
  exit 0
fi

if [ "$action" = "block" ]; then
  echo "Blocked by the workspace guard. $why $fix" >&2
  exit 2
fi

exit 0
