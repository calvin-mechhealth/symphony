defmodule SymphonyElixir.UsageProfileTest do
  use SymphonyElixir.TestSupport

  alias SymphonyElixir.Codex.UsageProfile

  test "resolves issue controls against workflow-owned usage profiles" do
    write_workflow_file!(Workflow.workflow_file_path(),
      max_turns: 20,
      codex_command: "codex app-server",
      codex_turn_timeout_ms: 3_600_000,
      codex_usage_profiles: %{
        deep: %{
          command: "codex --config 'model=\"gpt-5.5\"' --config model_reasoning_effort=high app-server",
          max_turns: 5,
          turn_timeout_ms: 7_000_000,
          token_budget: 100_000
        }
      }
    )

    issue = %Issue{
      id: "issue-usage-profile",
      identifier: "GH-1",
      title: "Use profile",
      state: "open",
      controls: %{
        "codex_usage_preset" => "deep",
        "codex_max_turns" => 6,
        "codex_time_budget_minutes" => 45
      }
    }

    profile = UsageProfile.resolve(issue, Config.settings!())

    assert profile.name == "deep"
    assert profile.command =~ "gpt-5.5"
    assert profile.max_turns == 6
    assert profile.turn_timeout_ms == 45 * 60_000
    assert profile.token_budget == 100_000
  end
end
