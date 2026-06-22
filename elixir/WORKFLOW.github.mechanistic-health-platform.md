---
tracker:
  kind: github
  endpoint: "https://api.github.com"
  repository: "mechanistic-health/platform"
  required_labels:
    - codex:symphony-ready
  active_states:
    - open
  terminal_states:
    - closed
polling:
  interval_ms: 15000
workspace:
  root: /home/mqckenc/projects/symphony-workspaces/mechanistic-health-platform
hooks:
  after_create: |
    gh repo clone mechanistic-health/platform .
    git config user.name "Symphony Codex"
    git config user.email "symphony-codex@users.noreply.github.com"
  before_run: |
    git fetch origin main --prune
  after_run: |
    if git diff --quiet -- .beads/interactions.jsonl; then
      :
    else
      git checkout -- .beads/interactions.jsonl
    fi
    git status --short
agent:
  max_concurrent_agents: 1
  max_turns: 3
codex:
  command: codex --config shell_environment_policy.inherit=all --config 'model="gpt-5.5"' --config model_reasoning_effort=high app-server
  approval_policy: never
  thread_sandbox: danger-full-access
  read_timeout_ms: 30000
  turn_sandbox_policy:
    type: dangerFullAccess
observability:
  dashboard_enabled: true
  refresh_ms: 1000
  render_interval_ms: 16
server:
  host: "127.0.0.1"
  port: 4580
---

You are working on a GitHub issue via Symphony.

Issue context:
Identifier: {{ issue.identifier }}
Title: {{ issue.title }}
Current state: {{ issue.state }}
Labels: {{ issue.labels }}
URL: {{ issue.url }}

Description:
{% if issue.description %}
{{ issue.description }}
{% else %}
No description provided.
{% endif %}

Operating rules:

1. Work only in this Symphony-created repository workspace.
2. Use the GitHub CLI already available in VM2 for issue, branch, and PR operations.
3. Never ask Calvin for approvals or manual GitHub actions.
4. Start from `origin/main`, create a task-specific branch, implement the issue, validate the smallest relevant proof, commit, push, and open a draft PR.
5. Keep the GitHub issue updated with concise evidence.
6. When a draft PR is open, remove the `codex:symphony-ready` label and add `codex:symphony-pr-open` so Symphony stops redispatching the same issue.
7. If blocked by missing auth or tooling, remove `codex:symphony-ready`, add `codex:symphony-blocked`, and comment with the exact blocker.
8. Do not run Beads or edit `.beads/*` unless the GitHub issue explicitly asks for it; GitHub Issues is the source of task state for this workflow.
9. Final message must contain only completed actions, validation evidence, PR URL if created, and blockers if any.
