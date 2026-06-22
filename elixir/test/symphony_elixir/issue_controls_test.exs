defmodule SymphonyElixir.IssueControlsTest do
  use SymphonyElixir.TestSupport

  alias SymphonyElixir.IssueControls

  test "uses conservative defaults when issue body has no controls" do
    controls = IssueControls.from_body("### Desired outcome\nDo the task.")

    assert controls["codex_usage_preset"] == "standard"
    assert controls["goal_mode"] == "task"
    assert controls["checkpoint_policy"] == "validated-slice"
    assert IssueControls.valid?(controls)
  end

  test "parses GitHub issue form control sections" do
    body = """
    ### Codex usage preset

    Deep - gpt-5.5 high, larger multi-file task

    ### Codex token budget

    120000

    ### Codex time budget minutes

    45

    ### Codex max turns

    6

    ### Goal mode

    Goal - persistent objective with explicit goal prompt

    ### Goal prompt

    Reach the accepted coverage target with validated checkpoint commits.

    ### Exact agent prompt

    Preserve the existing repo boundaries.

    ### Checkpoint policy

    Validated slice checkpoints
    """

    controls = IssueControls.from_body(body)

    assert controls["codex_usage_preset"] == "deep"
    assert controls["codex_token_budget"] == 120_000
    assert controls["codex_time_budget_minutes"] == 45
    assert controls["codex_max_turns"] == 6
    assert controls["goal_mode"] == "goal"
    assert controls["goal_prompt"] =~ "coverage target"
    assert controls["agent_prompt"] == "Preserve the existing repo boundaries."
    assert controls["checkpoint_policy"] == "validated-slice"
    assert IssueControls.valid?(controls)
  end

  test "rejects invalid controls with actionable errors" do
    body = """
    ### Codex usage preset

    Unlimited

    ### Codex token budget

    many

    ### Goal mode

    Goal - persistent objective with explicit goal prompt
    """

    controls = IssueControls.from_body(body)

    refute IssueControls.valid?(controls)
    assert IssueControls.error_summary(controls) =~ "Codex usage preset"
    assert IssueControls.error_summary(controls) =~ "Codex token budget"
    assert IssueControls.error_summary(controls) =~ "Goal prompt is required"
  end
end
