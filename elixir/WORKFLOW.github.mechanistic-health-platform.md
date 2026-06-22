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
  usage_profiles:
    light:
      command: codex --config shell_environment_policy.inherit=all --config 'model="gpt-5.5"' --config model_reasoning_effort=low app-server
      max_turns: 1
      turn_timeout_ms: 1800000
    standard:
      command: codex --config shell_environment_policy.inherit=all --config 'model="gpt-5.5"' --config model_reasoning_effort=high app-server
      max_turns: 3
      turn_timeout_ms: 3600000
    deep:
      command: codex --config shell_environment_policy.inherit=all --config 'model="gpt-5.5"' --config model_reasoning_effort=high app-server
      max_turns: 6
      turn_timeout_ms: 7200000
    max:
      command: codex --config shell_environment_policy.inherit=all --config 'model="gpt-5.5"' --config model_reasoning_effort=high app-server
      max_turns: 10
      turn_timeout_ms: 14400000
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

Codex Control Packet:
- Usage preset: {{ issue.controls.codex_usage_preset }}
- Token budget: {{ issue.controls.codex_token_budget }}
- Time budget minutes: {{ issue.controls.codex_time_budget_minutes }}
- Max turns: {{ issue.controls.codex_max_turns }}
- Goal mode: {{ issue.controls.goal_mode }}
- Checkpoint policy: {{ issue.controls.checkpoint_policy }}
{% if issue.controls.goal_prompt %}

Goal prompt:
{{ issue.controls.goal_prompt }}
{% endif %}
{% if issue.controls.agent_prompt %}

Exact agent prompt:
{{ issue.controls.agent_prompt }}
{% endif %}
{% if issue.controls.checkpoint_note %}

Checkpoint note:
{{ issue.controls.checkpoint_note }}
{% endif %}

Operating rules:

1. Work only in this Symphony-created repository workspace.
2. Use the GitHub CLI already available in VM2 for issue, branch, and PR operations.
3. Never ask Calvin for approvals or manual GitHub actions.
4. Start from `origin/main` and create a task-specific branch before implementation.
5. Mirror accepted repo work into Beads first using external ref `gh:mechanistic-health/platform#<issue>`, then claim or update that Bead with `bd update <id> --claim`.
6. If Goal mode is `goal`, treat the Goal prompt as the persistent governing objective. If Codex goal tools are available, create/use a goal for it; otherwise keep the objective mirrored in Beads notes plus GitHub issue/PR updates.
7. Implement only the accepted GitHub issue scope and mirrored Bead scope.
8. For validated slice checkpoints, use `npm run agent:symphony-checkpoint -- --issue <number> --bead <id> --message "<slice>" --check "<narrow validation command>"` after each meaningful verified slice. Keep checkpoint commits in branch history.
9. Open a draft PR after the first pushed checkpoint once the branch is reviewable. Continue additional validated checkpoint commits if accepted scope remains.
10. Keep the GitHub issue updated with concise evidence.
11. Do not remove `codex:symphony-ready` just because a checkpoint or draft PR exists. Remove it and add `codex:symphony-pr-open` only at final PR handoff.
12. If blocked by missing auth or tooling, remove `codex:symphony-ready`, add `codex:symphony-blocked`, update the Bead when one exists, and comment with the exact blocker.
13. Final message must contain only completed actions, validation evidence, PR URL if created, Beads ID, and blockers if any.
