# MCP servers, vendor-neutral

```text
.claude/mcp.json              ← ready-to-use config, one per client, at the path
.gemini/config/mcp_config.json   that client expects; install.sh copies them in
.codex/config.toml
mcp/
└── atlassian/            ← launcher + profile examples (read-only Confluence/Jira)
```

| Server | Reaches | Transport | Secrets from |
| --- | --- | --- | --- |
| `atlassian_dc` | Confluence/Jira **Server or Data Center**, incl. behind a VPN | stdio launcher | `~/.config/atlassian-mcp/onprem.env` |
| `atlassian_cloud` *(opt-in, not installed by default)* | Atlassian **Cloud**, via the same self-hosted server | stdio launcher | `~/.config/atlassian-mcp/cloud.env` |
| `atlassian_rovo` | Atlassian **Cloud**, via Atlassian's official Rovo MCP | `atlassian-mcp rovo` → `mcp-remote` → HTTPS, API token (Basic) | `~/.config/atlassian-mcp/rovo.env`: read-only token from the "Atlassian MCP" app; org admin must enable API-token auth |

## One config per client

There is no cross-vendor MCP config file — each client reads its own, and the
schemas differ enough that one file cannot serve all of them. So each is checked
in ready to use, at the path that client expects, and maintained by hand:

| Repo file | Installed to | Shape it needs | How |
| --- | --- | --- | --- |
| `.claude/mcp.json` | `~/.claude.json`, user scope | `"type": "http"` + `"url"`, or `"command"` + `"args"` | one `claude mcp add-json -s user` per server |
| `.gemini/config/mcp_config.json` | same path under `~` | stdio only, plus `excludeTools` | `jq` merge, so hand-added servers survive |
| `.codex/config.toml` | `~/.codex/config.toml` | stdio only, TOML | written whole (old file backed up), only if `~/.codex` exists |
| — | Cursor, VS Code, Zed | same shape as Claude Code | copy `.claude/mcp.json` |

**Adding a server means editing all three.** That is the cost of keeping them
readable and copy-able instead of generated.

Remote servers become a `mcp-remote` stdio bridge on Antigravity and Codex —
that works on every build, instead of betting on which remote-URL key a given
version accepts. Claude Code keeps native HTTP.

Everything is registered at **user scope**, so there is no project `.mcp.json` in
this repo. A launcher-backed server is skipped until its profile exists in
`~/.config/atlassian-mcp/`, so a half-configured customer never registers a
server that fails at spawn.

Two rules keep the rest portable:

1. **No secrets in a committed config.** Tokens come from the environment
   or a `chmod 600` profile file outside the repo.
2. **Anything with logic goes in a launcher on `PATH`**, not in client config —
   proxies, read-only enforcement, auth selection, header injection. Every
   client can spawn a command; almost none can express those. `install.sh` links
   the launchers into `~/.local/bin`, so all clients share one implementation and
   a fix lands everywhere at once.

---

# Atlassian: read-only Confluence + Jira

One command, one profile format, every client. Works against Server/Data Center
behind a SOCKS5 tunnel and against Cloud, without the agent being able to write
anything.

## Which backend for which instance

| Instance | Use | Why |
| --- | --- | --- |
| Cloud | `atlassian_rovo` | First-party, one read-scoped API token for Jira + Confluence, respects your Atlassian permissions |
| Cloud | or `atlassian_cloud` (opt-in) | Same tool names as your on-prem sites — one vocabulary everywhere |
| Server / Data Center | `atlassian_dc` | **The only option.** Rovo is Cloud-only *and* remote: it runs in Atlassian's cloud and can never reach an instance behind your customer's VPN |

Pick per customer. What stays constant is the config shape, not the backend —
that part Atlassian does not offer.

### `atlassian_cloud` vs `atlassian_rovo`

By default only `atlassian_dc` and `atlassian_rovo` are installed. `atlassian_cloud`
is not in the shipped client configs; see "Opting in to `atlassian_cloud`" below.

| | `atlassian_cloud` | `atlassian_rovo` |
| --- | --- | --- |
| Who maintains it | Community project `sooperset/mcp-atlassian` | Atlassian's own hosted MCP server |
| What runs locally | A podman container (`ghcr.io/sooperset/mcp-atlassian`, `--network host`, `cloud.env` passed in), or a Python process with `ATLASSIAN_MCP_RUNTIME=uvx` | No container: only `uvx mcp-proxy` (fallback `npx mcp-remote`), a stdio↔HTTPS bridge. The Jira/Confluence logic runs on Atlassian's side |
| Talks to | Your site's REST APIs, from your machine | `mcp.atlassian.com`, which calls Atlassian's internal APIs |
| Token | Jira and Confluence tokens. A *scoped* token is per app and only works on `api.atlassian.com/ex/{jira,confluence}/<cloudId>`, not the site URL; an unscoped token works on the site URL but is not read-only | One token from the "Atlassian MCP" app covers both products; an org admin must enable API-token auth |
| Read-only enforced by | Token scopes, the `ENABLED_TOOLS` allow-list and `READ_ONLY_MODE=true` (launcher) | Token scopes and the client permission rules only |
| Site binding | Fixed by `JIRA_URL` / `CONFLUENCE_URL`; `*_PROJECTS_FILTER` / `*_SPACES_FILTER` narrow it | None: the model passes `cloudId` per call (`atlassian-mcp cloudid <url>` prints it) |
| Tool names | Same as `atlassian_dc` (`jira_get_issue`, `confluence_search`, …) | Rovo's own (`getJiraIssue`, `searchConfluenceUsingCql`, …) |
| Versions | You pin them (`MCP_ATLASSIAN_VERSION`); `latest` can change tool names | Atlassian updates it; names changed between v1 and v2 |
| Support | Community issues; you handle upgrades | Atlassian, plus admin controls, audit and IP allowlist |
| VPN / SOCKS | Works (`ATLASSIAN_SOCKS_PROXY`) | Cloud only |

### Opting in to `atlassian_cloud`

Create `~/.config/atlassian-mcp/cloud.env` from `profiles/cloud.env.example`, then
add the server to the client configs you use (they are not shipped with it):

```json
"atlassian_cloud": { "type": "stdio", "command": "atlassian-mcp", "args": ["cloud"] }
```

For Claude Code / dcode that goes in `.claude/mcp.json` and `.deepagents/mcp.json`
(keep them identical); for Gemini and Codex, the same `command`/`args` in
`.gemini/config/mcp_config.json` and `.codex/config.toml`. Re-run `make install`.
The permission rules for `mcp__atlassian_cloud__*` are already in place.

## How the on-prem connection actually works

There is no MCP endpoint on the Atlassian side. Jira/Confluence DC do not speak
MCP at all: the MCP server **is** the local process your client spawns, and it
translates each tool call into ordinary REST calls against your instance.

```text
ON-PREM (DC)   client ──stdio (JSON-RPC)──► atlassian-mcp (local process)
                                               │ Authorization: Bearer <PAT>
                                               └─ socks5h://localhost:9999 ─► https://jira.internal/rest/api/2/…

CLOUD (Rovo)   client ──stdio──► atlassian-mcp rovo ──mcp-remote, HTTPS + API token──► mcp.atlassian.com/v2/mcp ──► Atlassian internal APIs
```

The two differ at every layer — transport (stdio subprocess vs remote HTTP), auth
(PAT bearer vs OAuth 2.1), and who makes the REST call (your machine, inside the
tunnel, vs Atlassian's cloud). That last one is why Rovo can never serve DC.

| Purpose | Server / Data Center | Cloud |
| --- | --- | --- |
| Jira issues / JQL | `/rest/api/2/issue/{key}`, `/rest/api/2/search` | `/rest/api/3/…` (ADF bodies) |
| Jira agile | `/rest/agile/1.0/board/…` | same |
| Confluence content / CQL | `/rest/api/content`, `/rest/api/content/search` | `/wiki/api/v2/pages`, `/wiki/rest/api/…` |
| Auth header | `Authorization: Basic base64(user:password)` | `Basic base64(email:token)` or OAuth |

Jira DC 9.12.x (LTS) and Confluence DC 9.2.x need nothing special: basic auth
against dedicated read-only service accounts and the `/rest/api/2` surface is unchanged.

## Setup

```bash
mkdir -p ~/.config/atlassian-mcp
cp mcp/atlassian/profiles/onprem.env.example ~/.config/atlassian-mcp/onprem.env
chmod 600 ~/.config/atlassian-mcp/onprem.env   # it holds the token
$EDITOR ~/.config/atlassian-mcp/onprem.env
make install
```

The profile filename must match the server's `args` in the client configs
(`onprem`, `cloud`). For a second customer, add a server to all three — say
`atlassian_globex` with `args: ["globex"]` — and a `globex.env` beside it. Keep
the `atlassian_` prefix: the permission rules in `.claude/settings.json` match
on the server name.

Smoke test without a client:

```bash
ssh -D 9999 -q -N bastion &
atlassian-mcp onprem   # should start and print nothing; Ctrl-C to stop
```

## Version independence

The launcher never names an API version. `mcp-atlassian` detects Cloud vs
Server/DC from the URL and the auth style — username + password (DC) vs
username + API token (Cloud) — then picks the right REST API per product (see the table
above) — so **the tool names and arguments are identical** on DC and on Cloud.
That is what makes one profile format cover both. Never set both auth styles in
one profile. Pin the server build per customer with `MCP_ATLASSIAN_VERSION=` if
you want reproducibility.

## Read-only, in four layers

Least trusted last — the model is the last line, not the first.

1. **The Atlassian account.** The service account (DC) or API token (Cloud) is
   read-only. On Cloud, use a *scoped* token with read scopes only. Nothing
   below matters if this is wrong.
2. **Tool filter** — `ENABLED_TOOLS` in `atlassian-mcp.sh` lists only read tools,
   so write tools are never advertised to the model at all.
3. **Server latch** — `READ_ONLY_MODE=true`, forced by the launcher regardless of
   what a profile says, so a mutating call is refused even if it is reachable.
4. **Client permissions** — `.claude/settings.json` denies every mutating tool
   name across all three servers (deny wins over allow in Claude Code) and allows
   the read ones without prompting. Gemini's equivalent is `excludeTools` in
   `.gemini/config/mcp_config.json`, Codex's is `disabled_tools` in
   `.codex/config.toml` (both for `atlassian_rovo` only — exact names, no
   prefixes; elsewhere layers 1–3 are the boundary).

Layer 4 is the only one that applies to `atlassian_rovo`, since you do not run
it. Tighten it further in Atlassian Administration, which lets an org admin
disable tools centrally.

`CONFLUENCE_SPACES_FILTER` / `JIRA_PROJECTS_FILTER` in the profile narrow *what*
is visible on top of that — worth setting per customer.

## VPN / SOCKS5

Set `ATLASSIAN_SOCKS_PROXY=socks5://localhost:9999` in the profile. The launcher
rewrites it to **`socks5h://`** so hostname resolution happens at the far end of
the tunnel — with plain `socks5://` the private Confluence hostname is resolved
locally and fails. It also pulls in `requests[socks]` so the SOCKS transport is
actually available, and sets `NO_PROXY` for loopback.

With `ATLASSIAN_MCP_RUNTIME=podman` the container runs with `--network host` so
`localhost:9999` still refers to your tunnel.

Caveats worth knowing:

- The tunnel must be up *before* the client starts the server; most clients spawn
  MCP servers once per session and do not retry.
- A corporate TLS-inspecting CA: add the CA to the system trust store rather than
  setting `CONFLUENCE_SSL_VERIFY=false`.
