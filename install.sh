#!/usr/bin/env bash
# Install the agent team, skills, and workflows from this repo into your
# user-level Claude Code config (~/.claude) so they work in ALL your repos.
# Idempotent: safe to re-run after pulling updates.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$REPO_DIR/.claude"
DEST="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"

command -v jq >/dev/null 2>&1 || { echo "ERROR: jq is required."; exit 1; }

echo "==> Installing into $DEST"
mkdir -p "$DEST/agents" "$DEST/skills" "$DEST/workflows" "$DEST/hooks"

sync() { # sync <subdir>
  if command -v rsync >/dev/null 2>&1; then
    rsync -a "$SRC/$1/" "$DEST/$1/"
  else
    cp -R "$SRC/$1/." "$DEST/$1/"
  fi
  echo "    synced $1/"
}
sync agents
sync skills
sync workflows
sync hooks

# ---- Merge env flag + manual-gate permissions into ~/.claude/settings.json ----
SETTINGS="$DEST/settings.json"
[ -f "$SETTINGS" ] || echo '{}' > "$SETTINGS"
TMP="$(mktemp)"
jq --slurpfile add "$SRC/settings.json" '
    .env = ((.env // {}) + $add[0].env)
  | .permissions = (.permissions // {})
  | .permissions.allow = (((.permissions.allow // []) + $add[0].permissions.allow) | unique)
  | .permissions.ask   = (((.permissions.ask   // []) + ($add[0].permissions.ask // [])) | unique)
  | .permissions.deny  = (((.permissions.deny  // []) + $add[0].permissions.deny ) | unique)
  # Ship the prompt-based "goal" hooks (definition-of-done) and the push guard
  # globally. unique keeps re-runs idempotent; an older push-guard entry (other
  # script path) is replaced rather than left to run alongside.
  | .hooks = (.hooks // {})
  | .hooks.PreToolUse   = (((.hooks.PreToolUse // [])
        | map(select(any(.hooks[]; .command | test("block-push-to-main")) | not)))
      + ($add[0].hooks.PreToolUse // []))
  | .hooks.Stop         = (((.hooks.Stop         // []) + ($add[0].hooks.Stop         // [])) | unique)
  | .hooks.SubagentStop = (((.hooks.SubagentStop // []) + ($add[0].hooks.SubagentStop // [])) | unique)
' "$SETTINGS" > "$TMP" && mv "$TMP" "$SETTINGS"
echo "    enabled agent teams + merged manual-gate permissions + goal hooks + push guard in settings.json"

# ---- Install the shared style/conventions file for every agent, every repo ----
# AGENTS.md is the single source of truth; Claude reads CLAUDE.md, Gemini and
# Antigravity read GEMINI.md/AGENTS.md, Codex reads AGENTS.md. Anything already
# there that we did not write is backed up rather than clobbered.
STYLE_SRC="$REPO_DIR/AGENTS.md"
MARKER="managed-by: francesco-z/ai-agents"

install_style() { # install_style <target-path>
  local target="$1"
  mkdir -p "$(dirname "$target")"
  if [ -e "$target" ] && ! grep -q "$MARKER" "$target" 2>/dev/null; then
    cp "$target" "$target.bak"
    echo "    NOTE: backed up your existing $(basename "$target") to $target.bak"
  fi
  cp "$STYLE_SRC" "$target"
  echo "    installed $target"
}

install_style "$DEST/CLAUDE.md"
GEMINI_DEST="${GEMINI_CONFIG_DIR:-$HOME/.gemini}"
install_style "$GEMINI_DEST/GEMINI.md"
install_style "$GEMINI_DEST/AGENTS.md"
install_style "${CODEX_HOME:-$HOME/.codex}/AGENTS.md"

# ---- Put the MCP launchers on PATH for every MCP client ---------------------
# Client configs reference the bare names, so Claude, Codex, Gemini and the rest
# all share one implementation. See mcp/README.md.
mkdir -p "$HOME/.local/bin"
ln -sf "$REPO_DIR/mcp/atlassian/atlassian-mcp.sh" "$HOME/.local/bin/atlassian-mcp"
ln -sf "$REPO_DIR/mcp/github/github-mcp.sh"       "$HOME/.local/bin/github-mcp"
ln -sf "$REPO_DIR/mcp/gitlab/gitlab-mcp.sh"       "$HOME/.local/bin/gitlab-mcp"
ln -sf "$REPO_DIR/mcp/grafana/grafana-mcp.sh"     "$HOME/.local/bin/grafana-mcp"
ln -sf "$REPO_DIR/mcp/kubernetes/kubernetes-mcp.sh" "$HOME/.local/bin/kubernetes-mcp"
# The push guard is copied, not linked, so it keeps working if this repo moves:
# Claude runs the copy synced to $DEST/hooks, Codex and Antigravity this one.
rm -f "$HOME/.local/bin/block-push-to-main"
cp "$REPO_DIR/.claude/hooks/block-push-to-main.sh" "$HOME/.local/bin/block-push-to-main"
echo "    linked ~/.local/bin/{atlassian-mcp,github-mcp,gitlab-mcp,grafana-mcp,kubernetes-mcp}"

# ---- Install the MCP servers each client is ready to use ---------------------
# The configs are checked in at the path each client expects — .claude/mcp.json,
# .gemini/config/mcp_config.json, .codex/config.toml — and installed as-is. Each
# client has its own schema, so the three are maintained side by side; keep them
# in step when you add a server. See mcp/README.md.
CLAUDE_MCP="$SRC/mcp.json"
PROFILE_DIR="${ATLASSIAN_MCP_PROFILE_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/atlassian-mcp}"
GITLAB_PROFILE_DIR="${GITLAB_MCP_PROFILE_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/gitlab-mcp}"
GRAFANA_PROFILE_DIR="${GRAFANA_MCP_PROFILE_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/grafana-mcp}"
KUBERNETES_PROFILE_DIR="${KUBERNETES_MCP_PROFILE_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/kubernetes-mcp}"

# A launcher-backed server is only installed once its profile exists, so a
# half-configured customer never leaves a server that fails at spawn.
SKIP=""
for name in $(jq -r '.mcpServers | keys[]' "$CLAUDE_MCP"); do
  cmd="$(jq -r --arg n "$name" '.mcpServers[$n].command // ""' "$CLAUDE_MCP")"
  if [ "$cmd" = "atlassian-mcp" ]; then
    profile="$(jq -r --arg n "$name" '.mcpServers[$n].args[0] // ""' "$CLAUDE_MCP")"
    [ -f "$PROFILE_DIR/$profile.env" ] || SKIP="$SKIP $name"
  elif [ "$cmd" = "gitlab-mcp" ]; then
    profile="$(jq -r --arg n "$name" '.mcpServers[$n].args[0] // ""' "$CLAUDE_MCP")"
    [ -f "$GITLAB_PROFILE_DIR/$profile.env" ] || SKIP="$SKIP $name"
  elif [ "$cmd" = "grafana-mcp" ]; then
    profile="$(jq -r --arg n "$name" '.mcpServers[$n].args[0] // ""' "$CLAUDE_MCP")"
    [ -f "$GRAFANA_PROFILE_DIR/$profile.env" ] || SKIP="$SKIP $name"
  elif [ "$cmd" = "kubernetes-mcp" ]; then
    profile="$(jq -r --arg n "$name" '.mcpServers[$n].args[0] // ""' "$CLAUDE_MCP")"
    [ -f "$KUBERNETES_PROFILE_DIR/$profile.env" ] || SKIP="$SKIP $name"
  fi
done

# Claude Code: user scope, one add per server. Re-adding rather than adding
# keeps re-runs idempotent.
if command -v claude >/dev/null 2>&1; then
  for name in $(jq -r '.mcpServers | keys[]' "$CLAUDE_MCP"); do
    case " $SKIP " in
      *" $name "*) echo "    skipped $name (no profile in ${XDG_CONFIG_HOME:-$HOME/.config}/$(jq -r --arg n "$name" '.mcpServers[$n].command' "$CLAUDE_MCP"))"; continue ;;
    esac
    claude mcp remove "$name" -s user >/dev/null 2>&1 || true
    claude mcp add-json -s user "$name" "$(jq -c --arg n "$name" '.mcpServers[$n]' "$CLAUDE_MCP")" >/dev/null 2>&1 \
      && echo "    registered $name (claude, user scope)" \
      || echo "    NOTE: could not register $name at user scope"
  done
else
  echo "    NOTE: 'claude' CLI not on PATH — MCP servers not registered. See mcp/README.md."
fi

# Antigravity / Gemini CLI: merged, not copied, so servers you added by hand survive.
GEM_MCP="${GEMINI_CONFIG_DIR:-$HOME/.gemini}/config/mcp_config.json"
mkdir -p "$(dirname "$GEM_MCP")"
[ -s "$GEM_MCP" ] || echo '{}' > "$GEM_MCP"
TMP="$(mktemp)"
jq --arg skip " $SKIP " --slurpfile add "$REPO_DIR/.gemini/config/mcp_config.json" '
  .mcpServers = ((.mcpServers // {}) + (
    $add[0].mcpServers
    | with_entries(.key as $k | select($skip | contains(" " + $k + " ") | not))))' "$GEM_MCP" > "$TMP"
mv "$TMP" "$GEM_MCP"
echo "    merged $GEM_MCP"

# Antigravity's push guard: merged, so hooks you added by hand survive.
GEM_HOOKS="${GEMINI_CONFIG_DIR:-$HOME/.gemini}/config/hooks.json"
[ -s "$GEM_HOOKS" ] || echo '{}' > "$GEM_HOOKS"
TMP="$(mktemp)"
jq -s '.[0] + .[1]' "$GEM_HOOKS" "$REPO_DIR/.gemini/config/hooks.json" > "$TMP" && mv "$TMP" "$GEM_HOOKS"
echo "    merged $GEM_HOOKS"

# Codex: TOML has no merge tool, so ~/.codex/config.toml is written whole from
# .codex/permissions.toml + .codex/config.toml (in that order: top-level keys
# must precede tables), minus the servers skipped above. Whatever was there is
# backed up first, so settings Codex or you added can be copied back.
if [ -d "$HOME/.codex" ]; then
  TMP="$(mktemp)"
  cat "$REPO_DIR/.codex/permissions.toml" "$REPO_DIR/.codex/config.toml" | awk -v skip=" $SKIP " '
    /^\[/ { drop = 0 }
    /^\[mcp_servers\./ { n = $0; gsub(/^\[mcp_servers\.|\]$/, "", n); drop = index(skip, " " n " ") > 0 }
    !drop' > "$TMP"
  if [ -f "$HOME/.codex/config.toml" ] && ! cmp -s "$TMP" "$HOME/.codex/config.toml"; then
    BAK="$HOME/.codex/config.toml.bak-$(date +%Y%m%d%H%M%S)"
    cp "$HOME/.codex/config.toml" "$BAK"
    echo "    NOTE: backed up your existing config.toml to $BAK"
  fi
  mv "$TMP" "$HOME/.codex/config.toml"
  mkdir -p "$HOME/.codex/rules"
  cp "$REPO_DIR/.codex/rules/ai-agents.rules" "$HOME/.codex/rules/ai-agents.rules"
  cp "$REPO_DIR/.codex/hooks.json" "$HOME/.codex/hooks.json"
  echo "    installed ~/.codex/config.toml, hooks.json and rules/ai-agents.rules"
fi

# ---- Deep Agents Code (dcode) -------------------------------------------------
# Skills need no install: dcode reads ~/.claude/skills directly. The rest is
# checked in under .deepagents/ (mcp.json and guardrails.json are verbatim copies
# of .claude/mcp.json and the permissions block of .claude/settings.json; keep them
# in step by hand like the other clients):
#   MCP         .deepagents/mcp.json -> merged into $DD/.mcp.json
#   guardrails  .deepagents/guardrails.json -> $DD/guardrails.json, enforced by the
#               dcode-guardrails hook (dcode has no allow/ask/deny files)
#   agents      .claude/agents/**.md -> subagents (name+description only; dcode
#               has no tool restrictions, so read-only agents get a prompt line)
#   workflows   .claude/workflows/*.js -> skills that run them through js_eval
DD="${DEEPAGENTS_HOME:-$HOME/.deepagents}"

# AGENTS.md is the agent's memory file in dcode, so conventions go in a managed
# block and everything else in the file is left alone.
put_block() { # put_block <memory-file> <source-file>
  local tmp; tmp="$(mktemp)"
  touch "$1"
  awk -v m="$MARKER" 'index($0, "BEGIN " m) { skip = 1 } !skip { print } index($0, "END " m) { skip = 0 }' "$1" > "$tmp"
  { cat "$tmp"; echo "<!-- BEGIN $MARKER -->"; cat "$2"; echo "<!-- END $MARKER -->"; } > "$1"
  rm -f "$tmp"
}
DD_AGENT="$DD/${DCODE_AGENT_NAME:-agent}"
if [ -d "$DD" ] || command -v dcode >/dev/null 2>&1; then
  mkdir -p "$DD_AGENT/skills" "$DD_AGENT/agents" "$DD/orchestrator"

  [ -s "$DD/.mcp.json" ] || echo '{}' > "$DD/.mcp.json"
  TMP="$(mktemp)"
  jq --arg skip " $SKIP " --slurpfile add "$REPO_DIR/.deepagents/mcp.json" '
    .mcpServers = ((.mcpServers // {}) + (
      $add[0].mcpServers
      | with_entries(.key as $k | select($skip | contains(" " + $k + " ") | not))))' "$DD/.mcp.json" > "$TMP"
  mv "$TMP" "$DD/.mcp.json"
  echo "    merged $DD/.mcp.json"

  cp "$REPO_DIR/.deepagents/guardrails.json" "$DD/guardrails.json"
  cp "$REPO_DIR/.deepagents/hooks/dcode-guardrails.py" "$HOME/.local/bin/dcode-guardrails"
  chmod +x "$HOME/.local/bin/dcode-guardrails"
  [ -s "$DD/hooks.json" ] || echo '{}' > "$DD/hooks.json"
  TMP="$(mktemp)"
  jq --slurpfile add "$REPO_DIR/.deepagents/hooks.json" '
    .hooks = (.hooks // {})
    | reduce ($add[0].hooks | keys[]) as $e (.;
        .hooks[$e] = (((.hooks[$e] // [])
          | map(select(any((.hooks // [])[]; .command | test("block-push-to-main|dcode-guardrails")) | not)))
          + $add[0].hooks[$e]))' "$DD/hooks.json" > "$TMP"
  mv "$TMP" "$DD/hooks.json"
  echo "    wrote $DD/guardrails.json, merged $DD/hooks.json (push guard + guardrails)"

  # Subagents: dcode reads only name, description and model, and gives every
  # subagent all tools; the orchestrator becomes its own agent profile instead.
  for f in $(find "$SRC/agents" -name '*.md'); do
    n="$(basename "$f" .md)"
    [ "$n" = orchestrator ] && continue
    mkdir -p "$DD_AGENT/agents/$n"
    awk -v ro="$(grep -q '^disallowedTools:.*Write' "$f" && echo 1)" '
      NR == 1 { fm = 1; print; next }
      fm && /^---$/ { fm = 0; print; if (ro) print "\nRead-only: never call write_file, edit_file or delete.\n"; next }
      fm { if ($0 ~ /^(name|description):/) print; next }
      { print }' "$f" > "$DD_AGENT/agents/$n/AGENTS.md"
  done
  put_block "$DD/orchestrator/AGENTS.md" <(awk 'NR == 1 { fm = 1; next } fm && /^---$/ { fm = 0; next } !fm' "$SRC/agents/orchestrator.md")
  echo "    installed subagents into $DD_AGENT/agents and the orchestrator profile ($DD/orchestrator)"

  for wf in "$SRC"/workflows/*.js; do
    n="$(basename "$wf" .js)"
    mkdir -p "$DD_AGENT/skills/$n"
    desc="$(sed -n "s/^  description: '\(.*\)',$/\1/p" "$wf" | head -1 | sed 's/"/\\"/g')"
    {
      cat "$REPO_DIR/.deepagents/workflow-prelude.js"
      echo "var args = null // REPLACE with the input described in the comments below"
      echo "await (async () => {"
      sed 's/^export const meta/const meta/' "$wf"
      echo "})()"
    } > "$DD_AGENT/skills/$n/workflow.js"
    cat > "$DD_AGENT/skills/$n/SKILL.md" <<EOF
---
name: $n
description: "$desc"
---

# $n

Orchestration script ported from Claude Code. To run it:

1. Read \`workflow.js\` from this skill's directory and replace the \`var args = null\`
   line with the input (the \`args\` shapes are documented in the script's comments).
2. Pass the whole file to ONE \`js_eval\` call. It fans out to the installed subagents
   through \`task()\`; report the object it returns.

Draft PRs only, never merge, never touch real environments — the push guard and
guardrails hooks enforce this for every subagent.
EOF
  done
  echo "    installed workflow skills into $DD_AGENT/skills"

  put_block "$DD_AGENT/AGENTS.md" "$STYLE_SRC"
  echo "    updated managed block in $DD_AGENT/AGENTS.md"
fi

# ---- Permission rules --------------------------------------------------------
# Each client's rules are a checked-in file in its own format, kept in step by
# hand: .claude/settings.json (merged above), .codex/permissions.toml and
# .codex/rules/ai-agents.rules (copied above), .gemini/antigravity-cli/settings.json
# (merged below). The push guard hook is global for all three, wired from
# .claude/settings.json, .codex/hooks.json and .gemini/config/hooks.json.
AGY_SRC="$REPO_DIR/.gemini/antigravity-cli/settings.json"

# Antigravity takes absolute paths only, so ~ and $XDG_RUNTIME_DIR are expanded
# on the way in; merged, so your own rules and other settings survive.
AGY_SETTINGS="${GEMINI_CONFIG_DIR:-$HOME/.gemini}/antigravity-cli/settings.json"
if [ -f "$AGY_SETTINGS" ]; then
  TMP="$(mktemp)"
  jq --arg h "$HOME" --arg run "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}" \
     --slurpfile add "$AGY_SRC" '
    def abs: map(sub("\\(~/"; "(\($h)/") | sub("\\$XDG_RUNTIME_DIR"; $run));
    .permissions = (.permissions // {})
    | .permissions.allow = (((.permissions.allow // []) + ($add[0].permissions.allow | abs)) | unique)
    | .permissions.ask   = (((.permissions.ask   // []) + ($add[0].permissions.ask   | abs)) | unique)
    | .permissions.deny  = (((.permissions.deny  // []) + ($add[0].permissions.deny  | abs)) | unique)' \
    "$AGY_SETTINGS" > "$TMP" && mv "$TMP" "$AGY_SETTINGS"
  chmod 600 "$AGY_SETTINGS"
  echo "    merged .gemini/antigravity-cli/settings.json into $AGY_SETTINGS"
fi

cat <<'EOF'

==> Done.

Two things to finish setup:

1) Make the GitHub MCP token available to your shell (it is read at runtime,
   never stored). Add this to ~/.bashrc or ~/.zshrc:

       export GITHUB_MCP_TOKEN="$(gh auth token)"

   atlassian_rovo needs no env var: put your email and a read-only API token
   (the "Atlassian MCP" app) in ~/.config/atlassian-mcp/rovo.env — read at
   spawn time, and make install registers it once the file exists (see
   mcp/atlassian/profiles/rovo.env.example).

2) Agent teams are experimental and opt-in. They are now enabled globally via
   CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1 in ~/.claude/settings.json. If you
   prefer an env var instead, add to your shell profile:

       export CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1

Restart Claude Code (or start a new session) to pick up the agents.
Verify with:  /agents   ·   /skills   ·   type / to see /multi-repo-feature and /troubleshoot-fanout
EOF
