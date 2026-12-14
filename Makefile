.PHONY: install uninstall list nightly help

help:
	@echo "make install    - install agents/skills/workflows into ~/.claude (all repos)"
	@echo "make uninstall  - remove the installed agents/skills/workflows from ~/.claude"
	@echo "make list       - list what is installed"
	@echo "make nightly    - run the nightly coding queue (QUEUE=... WORK_ROOT=...)"

install:
	@bash install.sh

uninstall:
	@DEST="$${CLAUDE_CONFIG_DIR:-$$HOME/.claude}"; \
	rm -f $$DEST/agents/orchestrator.md; \
	rm -rf $$DEST/agents/code $$DEST/agents/troubleshoot $$DEST/agents/research; \
	for s in terraform-troubleshooting kubernetes-troubleshooting node-npm-troubleshooting \
	         go-development python-scripting uat-testing multi-repo-workflow; do \
	  rm -rf $$DEST/skills/$$s; done; \
	rm -f $$DEST/workflows/multi-repo-feature.js $$DEST/workflows/troubleshoot-fanout.js; \
	rm -f $$DEST/hooks/block-push-to-main.sh; \
	rm -f $$HOME/.local/bin/atlassian-mcp $$HOME/.local/bin/github-mcp $$HOME/.local/bin/gitlab-mcp $$HOME/.local/bin/grafana-mcp $$HOME/.local/bin/kubernetes-mcp $$HOME/.local/bin/block-push-to-main; \
	GDEST="$${GEMINI_CONFIG_DIR:-$$HOME/.gemini}"; \
	XDEST="$${CODEX_HOME:-$$HOME/.codex}"; \
	for f in $$DEST/CLAUDE.md $$GDEST/GEMINI.md $$GDEST/AGENTS.md $$XDEST/AGENTS.md; do \
	  grep -q 'managed-by: francesco-z/ai-agents' $$f 2>/dev/null && rm -f $$f && echo "  removed $$f" || true; done; \
	DD="$${DEEPAGENTS_HOME:-$$HOME/.deepagents}"; DA="$$DD/$${DCODE_AGENT_NAME:-agent}"; \
	rm -f $$HOME/.local/bin/dcode-guardrails $$DD/guardrails.json; \
	for a in $$(find .claude/agents -name '*.md' ! -name orchestrator.md | sed 's,.*/,,;s,\.md$$,,'); do rm -rf $$DA/agents/$$a; done; \
	rm -rf $$DD/orchestrator $$DA/skills/multi-repo-feature $$DA/skills/troubleshoot-fanout; \
	[ -f $$DA/AGENTS.md ] && sed -i '/BEGIN managed-by: francesco-z\/ai-agents/,/END managed-by: francesco-z\/ai-agents/d' $$DA/AGENTS.md; \
	[ -f $$DD/hooks.json ] && jq '.hooks |= map_values(map(select(any((.hooks // [])[]; .command | test("block-push-to-main|dcode-guardrails")) | not)))' $$DD/hooks.json > $$DD/hooks.json.tmp && mv $$DD/hooks.json.tmp $$DD/hooks.json; \
	echo "Removed installed components from $$DEST (settings.json left untouched)."

list:
	@DEST="$${CLAUDE_CONFIG_DIR:-$$HOME/.claude}"; \
	echo "Agents:";    find $$DEST/agents -name '*.md' 2>/dev/null | sed 's,.*/,  ,'; \
	echo "Skills:";    find $$DEST/skills -name 'SKILL.md' 2>/dev/null | sed 's,/SKILL.md,,;s,.*/,  ,'; \
	echo "Workflows:"; find $$DEST/workflows -name '*.js' 2>/dev/null | sed 's,.*/,  ,'

nightly:
	@bash scripts/nightly-code.sh $(QUEUE) $(WORK_ROOT)
