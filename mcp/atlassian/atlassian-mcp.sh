#!/usr/bin/env bash
# Read-only Atlassian (Confluence + Jira) MCP server, launched the same way for
# every client: Claude Code, Codex, Gemini CLI, Cursor, VS Code, Zed.
#
#   atlassian-mcp <profile>
#
# A profile is an env file describing ONE Atlassian instance (Cloud or
# Server/Data Center) plus how to reach it. Read-only is enforced here — by the
# server's own tool filter — so it does not depend on the model behaving.
set -euo pipefail

# Atlassian Cloud publishes the site's cloudId unauthenticated at /_edge/tenant_info.
cloud_id() {
  local base id
  base="$(printf '%s' "$1" | sed -E 's#^(https?://[^/]+).*#\1#')"
  id="$(curl -fsS "$base/_edge/tenant_info" | sed -n 's/.*"cloudId" *: *"\([^"]*\)".*/\1/p')"
  [ -n "$id" ] || { echo "could not resolve cloudId for $base" >&2; return 1; }
  printf '%s\n' "$id"
}

if [ "${1:-}" = cloudid ]; then
  [ -n "${2:-}" ] || { echo "usage: $(basename "$0") cloudid <site-url>" >&2; exit 2; }
  cloud_id "$2"; exit
fi

PROFILE="${1:-${ATLASSIAN_MCP_PROFILE:-}}"
[ -n "$PROFILE" ] || { echo "usage: $(basename "$0") <profile>" >&2; exit 2; }

SELF_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
PROFILE_DIR="${ATLASSIAN_MCP_PROFILE_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/atlassian-mcp}"
ENV_FILE=""
for candidate in "$PROFILE_DIR/$PROFILE.env" "$SELF_DIR/profiles/$PROFILE.env"; do
  [ -f "$candidate" ] && { ENV_FILE="$candidate"; break; }
done
[ -n "$ENV_FILE" ] || { echo "no profile '$PROFILE' in $PROFILE_DIR or $SELF_DIR/profiles" >&2; exit 2; }

set -a; . "$ENV_FILE"; set +a

# ---- Rovo profile: bridge to Atlassian's hosted MCP with an API token ---------
# Read-only comes from the token's scopes (layer 1) and the client permission
# rules; ENABLED_TOOLS / READ_ONLY_MODE below only apply to the self-hosted server.
if [ -n "${ATLASSIAN_MCP_TOKEN:-}" ]; then
  : "${ATLASSIAN_MCP_EMAIL:?$ENV_FILE sets ATLASSIAN_MCP_TOKEN but not ATLASSIAN_MCP_EMAIL}"
  ROVO_AUTH_HEADER="Basic $(printf '%s:%s' "$ATLASSIAN_MCP_EMAIL" "$ATLASSIAN_MCP_TOKEN" | base64 | tr -d '\n')"
  ROVO_URL="${ATLASSIAN_MCP_URL:-https://mcp.atlassian.com/v2/mcp}"
  # Rovo tokens are not bound to a site: the model must pass cloudId per call.
  [ -z "${ATLASSIAN_MCP_SITE:-}" ] || echo "atlassian_rovo: $ATLASSIAN_MCP_SITE cloudId=$(cloud_id "$ATLASSIAN_MCP_SITE" || true)" >&2
  if command -v uvx >/dev/null 2>&1; then
    exec uvx mcp-proxy --transport streamablehttp --headers Authorization "$ROVO_AUTH_HEADER" "$ROVO_URL"
  fi
  # mcp-remote expands ${ROVO_AUTH_HEADER} itself, so the token stays out of argv.
  export ROVO_AUTH_HEADER
  exec npx -y mcp-remote "$ROVO_URL" --header 'Authorization:${ROVO_AUTH_HEADER}'
fi

# ---- Boundary 1: only read tools are exposed to the model at all -------------
# Tool names are identical on Cloud and Server/DC, so one list covers both.
READONLY_TOOLS="\
confluence_search,confluence_get_page,confluence_get_page_children,\
confluence_get_space_page_tree,confluence_get_page_history,confluence_get_comments,\
confluence_get_labels,confluence_get_attachments,confluence_download_attachment,\
confluence_search_user,\
jira_search,jira_get_issue,jira_get_project_issues,jira_search_fields,\
jira_get_transitions,jira_get_all_projects,jira_search_projects,\
jira_get_project_versions,jira_get_project_components,jira_get_agile_boards,\
jira_get_board_issues,jira_get_sprints_from_board,jira_get_sprint_issues,\
jira_get_link_types,jira_get_worklog,jira_get_user_profile,\
jira_batch_get_changelogs,jira_download_attachments"

export ENABLED_TOOLS="${ENABLED_TOOLS:-$READONLY_TOOLS}"
export READ_ONLY_MODE=true   # second latch: mutating calls are refused even if enabled

PROXY=""
if [ -n "${ATLASSIAN_SOCKS_PROXY:-}" ]; then
  case "$ATLASSIAN_SOCKS_PROXY" in
    socks5://*) PROXY="socks5h://${ATLASSIAN_SOCKS_PROXY#socks5://}" ;;
    *)          PROXY="$ATLASSIAN_SOCKS_PROXY" ;;
  esac
fi
NO_PROXY_VAL="${NO_PROXY:-localhost,127.0.0.1,::1}"

[ -n "${CONFLUENCE_URL:-}${JIRA_URL:-}" ] || { echo "$ENV_FILE sets neither CONFLUENCE_URL nor JIRA_URL" >&2; exit 2; }

PKG="mcp-atlassian${MCP_ATLASSIAN_VERSION:+==$MCP_ATLASSIAN_VERSION}"
case "${ATLASSIAN_MCP_RUNTIME:-podman}" in
  uvx)
    if [ -n "$PROXY" ]; then
      export SOCKS_PROXY="$PROXY" ALL_PROXY="$PROXY" all_proxy="$PROXY"
      export HTTP_PROXY="$PROXY" HTTPS_PROXY="$PROXY" http_proxy="$PROXY" https_proxy="$PROXY"
    fi
    export NO_PROXY="$NO_PROXY_VAL" no_proxy="$NO_PROXY_VAL"
    EXTRA=()
    [ -n "${ATLASSIAN_SOCKS_PROXY:-}" ] && EXTRA+=(--with "requests[socks]")
    exec uvx ${EXTRA[@]+"${EXTRA[@]}"} --from "$PKG" mcp-atlassian
    ;;
  podman)
    PROXY_ARGS=()
    if [ -n "$PROXY" ]; then
      PROXY_ARGS=(
        -e "SOCKS_PROXY=$PROXY" -e "ALL_PROXY=$PROXY" -e "all_proxy=$PROXY"
        -e "HTTP_PROXY=$PROXY" -e "HTTPS_PROXY=$PROXY" -e "http_proxy=$PROXY" -e "https_proxy=$PROXY"
      )
    fi
    # --network host so a SOCKS tunnel on localhost is reachable from the container.
    exec podman run --rm -i --network host --env-file "$ENV_FILE" \
      -e READ_ONLY_MODE -e ENABLED_TOOLS -e FASTMCP_CHECK_FOR_UPDATES=off \
      -e "NO_PROXY=$NO_PROXY_VAL" -e "no_proxy=$NO_PROXY_VAL" \
      ${PROXY_ARGS[@]+"${PROXY_ARGS[@]}"} \
      "ghcr.io/sooperset/mcp-atlassian:${MCP_ATLASSIAN_VERSION:-latest}"
    ;;
  *)
    echo "unknown ATLASSIAN_MCP_RUNTIME='$ATLASSIAN_MCP_RUNTIME' (uvx|podman)" >&2; exit 2 ;;
esac
